import OpenCircuitKit
import XCTest
import ZeppKit
@testable import OpenCircuit

/// Nights of the smart wake alarm, second by second: what the strap, the iPhone and the notifications are asked
/// to do. The real connection has its own tests; here it is a stand-in, and so is the clock.
@MainActor
final class SmartAlarmControllerTests: XCTestCase {
    private var now = Date()
    private var defaults = UserDefaults.standard
    private var folder = URL.temporaryDirectory
    private var slots: [String: FakeAlarmSlot] = [:]
    private var sounder = FakeSounder()
    private var awake = FakeAwake()
    private var center = FakeNoticeCenter()
    private var strap = FakeAlarmStrap { Date() }
    private var syncs = 0
    private var isStrapInUse = true
    private var calendar = Calendar(identifier: .gregorian)

    override func setUp() async throws {
        let suite = "SmartAlarmControllerTests"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        folder = URL.temporaryDirectory.appending(path: "SmartAlarmControllerTests-\(UUID().uuidString)")
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        now = try date(21, 22)      // a Monday evening
        slots = [:]
        sounder = FakeSounder()
        awake = FakeAwake()
        center = FakeNoticeCenter()
        strap = FakeAlarmStrap { [unowned self] in self.now }
        syncs = 0
        isStrapInUse = true
    }

    override func tearDown() async throws {
        strap.finishCall()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    /// December 2026: the 21st is a Monday.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second)))
    }

    /// A process: called twice on the same storage, it is the app iOS ended and started again.
    private func makeAlarm() -> SmartAlarmController {
        SmartAlarmController(.init(
            defaults: defaults, clock: { self.now }, calendar: { self.calendar }, strapInUse: { self.isStrapInUse },
            bedtime: { nil },
            slot: { name in
                let slot = self.slots[name] ?? FakeAlarmSlot { self.now }
                self.slots[name] = slot
                return slot
            },
            sounder: sounder, awake: awake, noticeCenter: center, nights: SmartAlarmNights(defaults: defaults, folder: folder),
            syncAfterNight: { self.syncs += 1 }, ticksByItself: false))
    }

    private var slot: FakeAlarmSlot { get throws { try XCTUnwrap(slots["main"]) } }

    private let everyDay = Set(1...7)

    private func settings(_ weekdays: Set<Int>, window: Int = 15) -> SmartWakeSettings {
        SmartWakeSettings(isOn: true, minuteOfDay: 7 * 60, windowMinutes: window, weekdays: weekdays)
    }

    private func weekly(_ weekdays: Set<Int>, _ minute: Int) -> Set<SmartWakePhoneAlarm.When> {
        Set(weekdays.map { .weekly(weekday: $0, minuteOfDay: minute) })
    }

    /// The iPhone's single alarms in the weeks after a morning it is quiet on.
    private func weeks(after ring: Date) -> Set<SmartWakePhoneAlarm.When> {
        Set((1...4).compactMap { calendar.date(byAdding: .day, value: 7 * $0, to: ring).map { .once($0) } })
    }

    private func settle(_ alarm: SmartAlarmController) async {
        for _ in 0..<4 { await Task.yield() }
        await alarm.phone.settled()
        await alarm.notices.settled()
    }

    /// Second after second, with a reading each while the strap streams.
    private func pass(_ alarm: SmartAlarmController, until end: Date, bpm: (Date) -> Int? = { _ in 52 }) async {
        while now < end {
            now += 1
            if strap.isStreaming, let value = bpm(now) { strap.nightHeartRateObserver?(value, now) }
            alarm.tick()
            // Lets a call that was just started reach the strap.
            for _ in 0..<3 { await Task.yield() }
        }
        await settle(alarm)
    }

    /// Armed on Monday evening, followed since 5:30 on Tuesday.
    private func nightRunning(_ settings: SmartWakeSettings) async throws -> SmartAlarmController {
        let alarm = makeAlarm()
        alarm.save(settings)
        alarm.strapIsReady(strap)
        await settle(alarm)
        now = try date(22, 5, 30)
        return alarm
    }

    // MARK: The promise at the wake-up time

    func testSavingPutsTheAlarmOnTheStrapAndTheIPhone() async throws {
        let alarm = makeAlarm()
        alarm.save(settings([2, 3, 4, 5, 6]))
        await settle(alarm)
        XCTAssertEqual(try slot.wanted, SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [2, 3, 4, 5, 6]))
        XCTAssertEqual(sounder.whens, weekly([2, 3, 4, 5, 6], 420), "the strap has nothing yet, so the iPhone doesn't wait for it")

        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertTrue(alarm.strapCovers)
        XCTAssertEqual(sounder.whens, weekly([2, 3, 4, 5, 6], 422), "two minutes to answer the strap first")
        XCTAssertEqual(alarm.phone.state(of: .alarm), .ready)
        XCTAssertEqual(makeAlarm().settings, alarm.settings, "kept for the next launch")
    }

    func testAStrapThatLosesItsAlarmLeavesTheDeadlineToTheIPhone() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        try slot.change(to: nil)
        await settle(alarm)
        XCTAssertEqual(sounder.whens, weekly(everyDay, 420))
    }

    /// Skipped, the app closed, and "Only on time" that never needs it again.
    func testASkippedDayComesBackOnTheIPhoneAndAsksForTheApp() async throws {
        let alarm = makeAlarm()
        alarm.save(settings([3, 4], window: 0))
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertTrue(center.dated.values.allSatisfy { if case .deadline = $0.notice { return true } else { return false } },
                      "the strap has it all: nobody has to open the app")
        alarm.skip()
        await settle(alarm)
        XCTAssertEqual(sounder.whens, weeks(after: try date(22, 7)).union(weekly([4], 422)))
        let reminders = center.dated.values.compactMap { note -> Date? in
            if case .evening(let deadline, false, true) = note.notice { return deadline } else { return nil }
        }
        XCTAssertEqual(reminders.min(), try date(29, 7), "the strap's Tuesday is still missing")
    }

    /// The night the clocks change. The strap goes by the clock it was given, and nobody may be there to set it.
    func testAStrapWhoseClockWillBeWrongLeavesTheTimeToTheIPhone() async throws {
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func at(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
        }
        now = try at(10, 31, 22)      // daylight saving time ends at two in the morning
        strap.clockOffset = -4 * 3600
        let alarm = makeAlarm()
        alarm.save(settings(everyDay, window: 0))
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertFalse(alarm.strapCovers)
        XCTAssertTrue(alarm.snapshot.strapClockIsOff)
        XCTAssertEqual(sounder.whens, weekly(everyDay, 420), "at the wake-up time itself")

        now = try at(11, 1, 9)
        strap.clockOffset = -5 * 3600
        alarm.refresh("app opened")
        await settle(alarm)
        XCTAssertTrue(alarm.strapCovers)
        XCTAssertFalse(alarm.snapshot.strapClockIsOff)
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))
    }

    /// Allowed in Settings, and the iPhone put down without coming back to the app.
    func testAPermissionGivenDuringTheNightCounts() async throws {
        sounder.answer = .denied
        let alarm = try await nightRunning(settings(everyDay))
        XCTAssertTrue(sounder.whens.isEmpty)
        sounder.answer = .allowed
        await pass(alarm, until: now.addingTimeInterval(32))
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))
    }

    /// Opened from the notice at seven, after iOS ended the app: the iPhone still goes off at 7:02, and it can be told not to.
    func testAnAppStartedAtTheWakeUpTimeKnowsTheIPhoneIsNext() async throws {
        let before = makeAlarm()
        before.save(settings(everyDay, window: 0))
        before.strapIsReady(strap)
        await settle(before)
        now = try date(22, 7, 0, 30)
        let alarm = makeAlarm()
        alarm.refresh("launch")
        alarm.cameToFront()
        await settle(alarm)
        XCTAssertEqual(alarm.snapshot.phoneState, .ready)
        let story = SmartAlarmStory.tell(alarm.snapshot, at: now, calendar: calendar)
        XCTAssertEqual(story.face, .due)
        XCTAssertNotNil(story.upCancels)
        alarm.iAmAwake()
        await settle(alarm)
        XCTAssertFalse(sounder.whens.contains(.weekly(weekday: 3, minuteOfDay: 422)))
        withExtendedLifetime(before) {}
    }

    /// Nothing about vibrating goes to the strap while its own alarm goes off, with or without a night.
    func testTheQuietMinuteNeedsNoNight() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay, window: 0))
        let hold = SmartAlarmLinkHold(defaults, calendar: calendar)
        XCTAssertNil(hold.times)
        XCTAssertFalse(hold.isQuiet(at: try date(22, 6, 59, 30)))
        XCTAssertTrue(hold.isQuiet(at: try date(22, 6, 59, 45)))
        XCTAssertTrue(hold.isQuiet(at: try date(22, 7, 1)))
        XCTAssertFalse(hold.isQuiet(at: try date(22, 7, 1, 15)))
        XCTAssertEqual(hold.quietMinute(after: now), try date(22, 6, 59, 40))
        alarm.skip()
        XCTAssertTrue(hold.isQuiet(at: try date(22, 7)), "the strap may not have heard of it")
        var off = alarm.settings
        off.isOn = false
        alarm.save(off)
        XCTAssertNil(hold.quietMinute(after: now))
    }

    /// Around the wake-up time the strap may say anything: the iPhone's alarm stays as it was planned.
    func testNothingButThePersonTouchesTheIPhonesAlarmAroundTheDeadline() async throws {
        let alarm = try await nightRunning(settings([], window: 0))
        now = try date(22, 6, 59, 10)
        alarm.tick()
        try slot.change(to: nil)
        await pass(alarm, until: try date(22, 7, 1, 58))
        XCTAssertEqual(sounder.whens, [.once(try date(22, 7, 2))])
        sounder.sounding = Set(sounder.alarms.keys)
        await pass(alarm, until: try date(22, 7, 6))
        XCTAssertEqual(sounder.whens, [.once(try date(22, 7, 2))], "it is going off")
        XCTAssertFalse(alarm.settings.isOn, "once, then off")
    }

    func testANightThatOnlyListensNeverChangesTheIPhone() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        let before = sounder.log
        await pass(alarm, until: try date(22, 7, 10))
        XCTAssertEqual(sounder.log, before)
        XCTAssertEqual(try slot.wishes.count, 1)
    }

    // MARK: The early call

    func testAJumpInTheWindowVibratesTheStrapOnce() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        let jump = try date(22, 6, 47)
        await pass(alarm, until: jump) { _ in 52 }
        XCTAssertEqual(alarm.tonight, .following)
        XCTAssertTrue(awake.isOn)
        XCTAssertTrue(alarm.hold.isInWindow(at: now))
        XCTAssertEqual(strap.loginChecks, 1)
        XCTAssertEqual(try slot.checks, 2, "when the night begins and right before the window")

        await pass(alarm, until: jump.addingTimeInterval(20)) { _ in 70 }
        XCTAssertEqual(strap.calls, [SmartWakePattern.steady.call])
        XCTAssertEqual(alarm.tonight, .calling)
        guard case .called(let at, let deadline, _)? = center.posted.first else { return XCTFail("no notice") }
        XCTAssertLessThan(at.timeIntervalSince(jump), 15)
        XCTAssertEqual(deadline, try date(22, 7))

        strap.finishCall()
        await pass(alarm, until: try date(22, 6, 50)) { _ in 70 }
        XCTAssertEqual(alarm.tonight, .called(at: at))
        XCTAssertFalse(strap.isStreaming)
        XCTAssertTrue(awake.isOn, "until the iPhone's alarm has gone off")
        XCTAssertTrue(alarm.hold.holds(at: now))

        await pass(alarm, until: try date(22, 7, 4)) { _ in 80 }
        XCTAssertEqual(strap.calls.count, 1)
        XCTAssertNil(alarm.night)
        XCTAssertFalse(alarm.hold.holds(at: now))
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(alarm.mornings.first?.outcome, .calledEarly(at: at))
        XCTAssertEqual(alarm.mornings.first?.usualHeartRate, 52)
        XCTAssertTrue(center.onLockScreen.isEmpty, "nothing about a morning that is over")
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))

        await pass(alarm, until: try date(22, 7, 7))
        XCTAssertFalse(awake.isOn)
    }

    func testAnUnansweredCallIsTriedAgainAndSaid() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        strap.answers = false
        await pass(alarm, until: try date(22, 6, 47)) { _ in 52 }
        await pass(alarm, until: try date(22, 6, 48)) { _ in 70 }
        XCTAssertEqual(strap.calls.count, 1)
        XCTAssertTrue(center.posted.isEmpty, "nothing vibrated, so nothing is claimed")
        XCTAssertTrue(strap.isStreaming)
        await pass(alarm, until: try date(22, 7, 4)) { _ in 70 }
        XCTAssertGreaterThan(strap.calls.count, 1)
        XCTAssertEqual(alarm.mornings.first?.outcome, .couldNotFollow(.strapDidNotAnswer))
    }

    func testAWindowOfZeroNeedsNoNight() async throws {
        let alarm = try await nightRunning(settings(everyDay, window: 0))
        await pass(alarm, until: try date(22, 5, 32))
        XCTAssertNil(alarm.night)
        XCTAssertFalse(awake.isOn)
        XCTAssertFalse(strap.isStreaming)
        XCTAssertNil(alarm.hold.times)
        XCTAssertEqual(alarm.tonight, .off)
    }

    func testTheNightBeginsTenHoursBeforeAndOnlyWithTheStrap() async throws {
        now = try date(21, 20, 59)
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        alarm.strapIsReady(strap)
        XCTAssertNil(alarm.night)
        XCTAssertEqual(alarm.tonight, .later(from: try date(21, 21)))
        XCTAssertFalse(awake.isOn)

        alarm.strapIsGone()
        now = try date(21, 21, 30)
        alarm.refresh("app opened")
        XCTAssertNil(alarm.night)
        XCTAssertEqual(alarm.tonight, .strapAway(since: nil))
        XCTAssertTrue(awake.isOn, "the strap may come any moment, and iOS's own alarm can be late on an idle iPhone")
        alarm.strapIsReady(strap)
        XCTAssertNotNil(alarm.night)
        XCTAssertTrue(strap.isStreaming)
        XCTAssertTrue(alarm.hold.holds(at: now))
    }

    // MARK: "I'm up"

    /// One tap by someone half asleep: the iPhone stays quiet, the strap still vibrates at seven.
    func testBeingUpQuietsTheIPhoneAndLeavesTheStrap() async throws {
        let alarm = try await nightRunning(settings([3, 4]))
        await pass(alarm, until: try date(22, 6, 47)) { _ in 52 }
        await pass(alarm, until: try date(22, 6, 47, 20)) { _ in 70 }
        XCTAssertEqual(alarm.tonight, .calling)

        alarm.iAmAwake()
        await settle(alarm)
        XCTAssertGreaterThan(strap.stops, 0)
        XCTAssertEqual(try slot.held, SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3, 4]))
        XCTAssertEqual(sounder.whens, weeks(after: try date(22, 7, 2)).union([.weekly(weekday: 4, minuteOfDay: 422)]))
        let sevenOnTuesday = try date(22, 7)
        XCTAssertFalse(center.dated.values.contains { $0.notice.deadline == sevenOnTuesday }, "no notice about an alarm that is gone")
        XCTAssertNil(alarm.night)
        XCTAssertFalse(alarm.hold.holds(at: now), "the person can sync now")
        XCTAssertEqual(syncs, 1)
        XCTAssertNotNil(alarm.mornings.first?.confirmedAt)
        XCTAssertTrue(center.onLockScreen.isEmpty)
        XCTAssertTrue(awake.isOn, "time for the sync")
        XCTAssertEqual(alarm.tonight, .over)

        await pass(alarm, until: try date(22, 7, 6))
        XCTAssertNil(alarm.night, "nobody follows someone who is up")
        XCTAssertEqual(try slot.held, SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3, 4]))
        XCTAssertEqual(sounder.whens, weekly([3, 4], 422))
        XCTAssertNil(alarm.settings.phoneQuiet)
        XCTAssertFalse(awake.isOn)
    }

    func testASecondTapSilencesTheStrapTooForThatMorning() async throws {
        let alarm = try await nightRunning(settings([3, 4]))
        await pass(alarm, until: try date(22, 6, 50))
        alarm.iAmAwake()
        alarm.skip()
        await settle(alarm)
        XCTAssertEqual(try slot.held, SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [4]))
        XCTAssertEqual(alarm.snapshot.skipped, try date(22, 7))
        XCTAssertTrue(awake.isOn, "the strap needs its Tuesday back")

        await pass(alarm, until: try date(22, 7, 6))
        XCTAssertEqual(try slot.held, SmartWakeStrapAlarm(minuteOfDay: 420, weekdays: [3, 4]))
        XCTAssertEqual(sounder.whens, weekly([3, 4], 422))
        await pass(alarm, until: try date(22, 7, 8))
        XCTAssertFalse(awake.isOn)
    }

    /// Whoever opens the app has noticed the vibration. Nothing else changes.
    func testOpeningTheAppStopsTheEarlyVibrationOnly() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: try date(22, 6, 47)) { _ in 52 }
        await pass(alarm, until: try date(22, 6, 47, 20)) { _ in 70 }
        XCTAssertEqual(strap.calls.count, 1)
        let stopsBefore = strap.stops
        alarm.cameToFront()
        await settle(alarm)
        XCTAssertGreaterThan(strap.stops, stopsBefore)
        XCTAssertNil(alarm.settings.phoneQuiet)
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))
        XCTAssertEqual(try slot.held?.weekdays, everyDay)
    }

    func testBeingAwakeWhileTheIPhoneSoundsSilencesIt() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        now = try date(22, 7, 2, 5)
        sounder.sounding = Set(sounder.alarms.filter { $0.value == .weekly(weekday: 3, minuteOfDay: 422) }.keys)
        XCTAssertEqual(sounder.sounding.count, 1)
        alarm.iAmAwake()
        await settle(alarm)
        XCTAssertTrue(sounder.sounding.isEmpty)
        XCTAssertFalse(sounder.whens.contains(.weekly(weekday: 3, minuteOfDay: 422)))
        XCTAssertEqual(try slot.held?.weekdays, everyDay, "the strap's alarm is over already")
        await pass(alarm, until: try date(22, 7, 6))
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))
    }

    func testAnOldNoticeSilencesNothing() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        alarm.iAmAwake(deadline: try date(20, 7))
        XCTAssertNil(alarm.settings.phoneQuiet)
        alarm.iAmAwake(deadline: try date(22, 7))
        XCTAssertEqual(alarm.settings.phoneQuiet, try date(22, 7))
    }

    /// Taken back at once: the alarm is as it was, but nobody calls someone who is holding the phone.
    func testTakingItBackSetsEverythingAgainWithoutAnEarlyCall() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: try date(22, 6, 46))
        alarm.iAmAwake()
        await settle(alarm)
        alarm.unskip()
        await settle(alarm)
        XCTAssertEqual(try slot.held?.weekdays, everyDay)
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))
        XCTAssertNil(alarm.mornings.first?.confirmedAt)
        XCTAssertNotNil(alarm.night)
        await pass(alarm, until: try date(22, 6, 59)) { _ in 90 }
        XCTAssertTrue(strap.calls.isEmpty)
    }

    func testSkippingTomorrowInTheEvening() async throws {
        let alarm = makeAlarm()
        alarm.save(settings([3]))
        alarm.strapIsReady(strap)
        XCTAssertNotNil(alarm.night)
        alarm.skip()
        await settle(alarm)
        XCTAssertNil(alarm.night)
        XCTAssertTrue(alarm.mornings.isEmpty, "nothing happened yet")
        XCTAssertEqual(try slot.held?.isEnabled, false)
        XCTAssertEqual(sounder.whens, weeks(after: try date(22, 7)), "until the strap has its alarm back, the iPhone doesn't wait")
        XCTAssertEqual(alarm.snapshot.skipped, try date(22, 7))
        XCTAssertNil(alarm.snapshot.strapStillGoesOff)
    }

    func testAStrapOutOfReachStillGoesOffOnASkippedMorning() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        alarm.strapIsGone()
        alarm.skip()
        await settle(alarm)
        XCTAssertEqual(alarm.snapshot.strapStillGoesOff, try date(22, 7))
        XCTAssertFalse(sounder.whens.contains(.weekly(weekday: 3, minuteOfDay: 422)))
    }

    // MARK: The app ends, the strap goes away

    func testAnAppIOSEndedGoesOnWithTheNight() async throws {
        let first = try await nightRunning(settings(everyDay))
        await pass(first, until: try date(22, 6, 30))
        // iOS ends the app; the strap's stream dies with it.
        strap = FakeAlarmStrap { [unowned self] in self.now }
        awake = FakeAwake()
        now = try date(22, 6, 32)
        let second = makeAlarm()
        second.refresh("launch")
        XCTAssertTrue(second.hold.holds(at: now), "before anything else could take the link")
        XCTAssertTrue(awake.isOn, "the strap may be back any moment")
        XCTAssertNil(second.night)
        second.strapIsReady(strap)
        XCTAssertEqual(second.night?.isReady, true, "the readings of before tell what is usual")

        await pass(second, until: try date(22, 6, 47)) { _ in 52 }
        await pass(second, until: try date(22, 6, 47, 20)) { _ in 70 }
        XCTAssertEqual(strap.calls.count, 1)

        // And again, right after the call.
        strap.finishCall()
        await settle(second)
        strap = FakeAlarmStrap { [unowned self] in self.now }
        let third = makeAlarm()
        third.refresh("launch")
        third.strapIsReady(strap)
        await pass(third, until: try date(22, 6, 58)) { _ in 80 }
        XCTAssertTrue(strap.calls.isEmpty, "nobody is called twice")
    }

    /// Up before the strap was back: what the app saw until iOS ended it stays, and nobody waits for the night any more.
    func testBeingUpAfterIOSEndedTheAppKeepsWhatTheNightSaw() async throws {
        let first = try await nightRunning(settings(everyDay))
        await pass(first, until: try date(22, 6, 48))
        now = try date(22, 6, 50)
        let second = makeAlarm()
        second.refresh("launch")
        XCTAssertTrue(second.hold.holds(at: now))
        second.iAmAwake()
        XCTAssertFalse(second.hold.holds(at: now), "the person can sync now")
        now = try date(22, 7, 4)
        second.refresh("clock")
        XCTAssertEqual(second.mornings.count, 1)
        XCTAssertEqual(second.mornings.first?.outcome, .wasUp(at: try date(22, 6, 50)))
        XCTAssertGreaterThan(second.mornings.first?.heardSeconds ?? 0, 100)
        XCTAssertFalse(awake.isOn)
    }

    func testALeftoverNightThatIsNoLongerWantedLeavesNoRecord() async throws {
        let changes: [@MainActor (SmartAlarmController) -> Void] = [
            { $0.skip() },
            { alarm in
                var off = alarm.settings
                off.isOn = false
                alarm.save(off)
            },
            { alarm in
                var onTime = alarm.settings
                onTime.windowMinutes = 0
                alarm.save(onTime)
            },
        ]
        for change in changes {
            defaults.removePersistentDomain(forName: "SmartAlarmControllerTests")
            now = try date(21, 22)
            strap = FakeAlarmStrap { [unowned self] in self.now }
            let first = try await nightRunning(settings(everyDay))
            await pass(first, until: now.addingTimeInterval(5))
            let second = makeAlarm()
            second.refresh("launch")
            XCTAssertNotNil(second.env.nights.tonight)
            change(second)
            await settle(second)
            XCTAssertNil(second.env.nights.tonight)
            XCTAssertFalse(second.hold.holds(at: now))
            now = try date(22, 7, 10)
            second.refresh("clock")
            XCTAssertTrue(second.mornings.isEmpty, "\(second.mornings)")
        }
    }

    func testTheStrapComesBackWithANewConnection() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: try date(22, 6, 20))
        strap.drop()
        strap.nightStreamReport.restarts = 4
        alarm.strapIsGone()
        let record = try String(contentsOf: XCTUnwrap(alarm.actions.nightFiles().first), encoding: .utf8)
        XCTAssertTrue(record.contains("4 restarts"), "each connection counts from zero, so its counts are written before it goes")
        XCTAssertEqual(record.components(separatedBy: "strap battery").count, 2, "the level the night began with, once")
        await pass(alarm, until: try date(22, 6, 30))
        guard case .strapAway(let since) = alarm.tonight else { return XCTFail("\(alarm.tonight)") }
        XCTAssertEqual(since, try date(22, 6, 20))
        XCTAssertTrue(awake.isOn)

        let next = FakeAlarmStrap { [unowned self] in self.now }
        strap = next
        alarm.strapIsReady(next)
        XCTAssertTrue(next.isStreaming)
        await pass(alarm, until: try date(22, 6, 47)) { _ in 52 }
        XCTAssertEqual(alarm.tonight, .following)
        await pass(alarm, until: try date(22, 6, 47, 20)) { _ in 70 }
        XCTAssertEqual(next.calls.count, 1)
    }

    func testAnAlmostEmptyStrapIsLeftAloneAndFollowedOnceCharged() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        strap.batteryPercent = 18
        alarm.strapIsReady(strap)
        await pass(alarm, until: now.addingTimeInterval(3))
        XCTAssertFalse(strap.isStreaming)
        XCTAssertEqual(alarm.tonight, .lowBattery)
        strap.batteryPercent = 22
        await pass(alarm, until: now.addingTimeInterval(3))
        XCTAssertFalse(strap.isStreaming)
        // Without the stream nobody else asks, and the strap doesn't say by itself that it was charged.
        let reads = strap.batteryReads
        await pass(alarm, until: now.addingTimeInterval(601))
        XCTAssertEqual(strap.batteryReads, reads + 2)
        strap.batteryPercent = 25
        await pass(alarm, until: now.addingTimeInterval(3))
        XCTAssertTrue(strap.isStreaming)
        XCTAssertEqual(alarm.tonight, .following)
    }

    func testAStrapOnTheTableIsSaidWithinAMinute() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(5))
        strap.nightStream = .noReading(since: now)
        await pass(alarm, until: now.addingTimeInterval(59)) { _ in nil }
        XCTAssertEqual(alarm.tonight, .following)
        await pass(alarm, until: now.addingTimeInterval(2)) { _ in nil }
        guard case .notWorn = alarm.tonight else { return XCTFail("\(alarm.tonight)") }
    }

    /// Its last answer said "charging". Then it was put on, and nobody has asked since.
    func testAStrapThatIsReadIsNotOnItsCharger() async throws {
        strap.charging = true
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(2))
        XCTAssertFalse(alarm.isStrapCharging)
        strap.nightStream = .noReading(since: now)
        await pass(alarm, until: now.addingTimeInterval(2)) { _ in nil }
        XCTAssertTrue(alarm.isStrapCharging)
    }

    /// A workout nobody ended has the strap's heart rate all night.
    func testAStreamThatOnlyWaitsIsNotCalledFollowing() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(5))
        XCTAssertEqual(alarm.tonight, .following)
        let last = now
        strap.nightStream = .waiting
        await pass(alarm, until: last.addingTimeInterval(599)) { _ in nil }
        XCTAssertEqual(alarm.tonight, .following, "a sync takes minutes too")
        await pass(alarm, until: last.addingTimeInterval(601)) { _ in nil }
        XCTAssertEqual(alarm.tonight, .noHeartRate(since: last))
        XCTAssertEqual(alarm.night?.morning.problem, .noHeartRate)
    }

    /// Swiped away to make it stop: left alone, the strap would vibrate on by itself.
    func testClosingTheAppDuringTheEarlyVibrationStopsIt() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: try date(22, 6, 47)) { _ in 52 }
        await pass(alarm, until: try date(22, 6, 47, 20)) { _ in 70 }
        let stops = strap.stops
        XCTAssertTrue(alarm.appWillTerminate(), "the stop needs a moment to leave")
        XCTAssertGreaterThan(strap.stops, stops)
        XCTAssertFalse(center.posted.contains { if case .closed = $0 { return true } else { return false } }, "it did vibrate early")
    }

    func testClosingTheAppSaysSoOnce() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(5))
        alarm.appWillTerminate()
        XCTAssertEqual(center.posted, [.closed(deadline: try date(22, 7))])
        let idle = makeAlarm()
        idle.appWillTerminate()
        XCTAssertEqual(center.posted.count, 1, "nothing to say without a night")
    }

    /// Deleted on the strap at night, with the iPhone told to stay silent: no notice may say that the alarm stands.
    func testNoNoticeClaimsAnAlarmThatNothingHolds() async throws {
        var chosen = settings(everyDay)
        chosen.phoneRings = false
        let alarm = try await nightRunning(chosen)
        await pass(alarm, until: now.addingTimeInterval(5))
        try slot.change(to: nil)
        await pass(alarm, until: try date(22, 6, 47)) { _ in 52 }
        await pass(alarm, until: try date(22, 6, 47, 20)) { _ in 70 }
        guard case .called(_, _, let isStillSet)? = center.posted.last else { return XCTFail("\(center.posted)") }
        XCTAssertFalse(isStillSet)
        XCTAssertFalse(try XCTUnwrap(center.posted.last).copy.body.contains("still on"))
        XCTAssertTrue(alarm.readiness.contains("isn't saved yet"), alarm.readiness)
    }

    // MARK: Changes by the person

    func testTurningItOffEndsTheNightAndEveryAlarm() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(5))
        var off = alarm.settings
        off.isOn = false
        alarm.save(off)
        await settle(alarm)
        XCTAssertNil(alarm.night)
        XCTAssertFalse(strap.isStreaming)
        XCTAssertFalse(awake.isOn)
        XCTAssertNil(try slot.held)
        XCTAssertTrue(sounder.whens.isEmpty)
        XCTAssertTrue(center.dated.isEmpty)
        XCTAssertTrue(alarm.mornings.isEmpty)
    }

    func testAnotherTimeMakesAnotherNight() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(5))
        var later = alarm.settings
        later.minuteOfDay = 8 * 60
        alarm.save(later)
        await settle(alarm)
        XCTAssertEqual(alarm.night?.occurrence.deadline, try date(22, 8))
        XCTAssertTrue(strap.isStreaming)
        XCTAssertEqual(alarm.hold.times?.deadline, try date(22, 8))
        XCTAssertEqual(sounder.whens, weekly(everyDay, 482))
        XCTAssertTrue(alarm.mornings.isEmpty)
    }

    func testAnotherTimeZoneMovesAOneTimeAlarm() async throws {
        let alarm = makeAlarm()
        alarm.save(settings([]))
        await settle(alarm)
        XCTAssertEqual(alarm.settings.onceDeadline, try date(22, 7))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))
        alarm.clockChanged()
        await settle(alarm)
        XCTAssertEqual(alarm.settings.onceDeadline, try date(22, 7), "seven o'clock there")
        XCTAssertEqual(sounder.whens, [.once(try date(22, 7))])
    }

    /// Five in the morning, once, for an early flight. It went off while the app wasn't running, and the plane has landed.
    func testAOneTimeAlarmThatWentOffIsNotSetAgainInAnotherTimeZone() async throws {
        let before = makeAlarm()
        before.save(settings([], window: 0))
        await settle(before)
        now = try date(22, 12)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))
        let alarm = makeAlarm()
        alarm.clockChanged()
        await settle(alarm)
        XCTAssertFalse(alarm.settings.isOn)
        XCTAssertNil(try slot.wanted)
        withExtendedLifetime(before) {}
    }

    func testChoosingTheRingTakesTheAlarmWithIt() async throws {
        let alarm = try await nightRunning(settings(everyDay))
        await pass(alarm, until: now.addingTimeInterval(5))
        alarm.strapIsPutAside()
        isStrapInUse = false
        alarm.strapIsGone()
        await settle(alarm)
        XCTAssertFalse(alarm.settings.isOn)
        XCTAssertTrue(sounder.whens.isEmpty)
        XCTAssertFalse(awake.isOn)
        XCTAssertNil(alarm.hold.times)
    }

    // MARK: Notices and records

    func testEveryEveningIsRemindedExceptOneThatRuns() async throws {
        now = try date(21, 12)
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        await settle(alarm)
        let evenings = { self.center.dated.values.filter { if case .evening = $0.notice { return true } else { return false } }.map(\.at).sorted() }
        XCTAssertEqual(evenings().count, 7)
        XCTAssertEqual(evenings().first, try date(21, 22, 30))
        now = try date(21, 21, 30)
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertEqual(evenings().first, try date(22, 22, 30), "tonight runs already")
    }

    func testTheButtonIsOfferedAtTheDeadlineOnlyWhenTheIPhoneWaits() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        await settle(alarm)
        let deadlines = { self.center.dated.values.filter { if case .deadline = $0.notice { return true } else { return false } }.map(\.at).sorted() }
        XCTAssertTrue(deadlines().isEmpty, "the iPhone sounds at that very moment")
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertEqual(deadlines().first, try date(22, 7))
        XCTAssertEqual(deadlines().count, 7)
    }

    func testNoNoticePromisesAnIPhoneThatMayNotSound() async throws {
        sounder.answer = .denied
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertTrue(alarm.strapCovers)
        XCTAssertFalse(center.dated.values.contains { if case .deadline = $0.notice { return true } else { return false } })
    }

    /// Without them there is no reminder and no button, and the page says so. Allowed later in Settings, they are all there.
    func testNotificationsThatAreOffAreSaidAndPlannedOnceAllowed() async throws {
        center.answer = .denied
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        alarm.strapIsReady(strap)
        await alarm.checkNotices()
        await settle(alarm)
        XCTAssertTrue(alarm.snapshot.isMuted)
        XCTAssertTrue(center.dated.isEmpty)
        let page = { SmartAlarmStory.tell(alarm.snapshot, at: self.now, calendar: self.calendar) }
        XCTAssertTrue(page().footer?.contains("Notifications are off") == true, page().footer ?? "")
        XCTAssertEqual(page().headline?.tone, .quiet, "the alarm itself is fine")

        center.answer = .allowed
        await alarm.checkNotices()
        await settle(alarm)
        XCTAssertFalse(alarm.snapshot.isMuted)
        XCTAssertFalse(center.dated.isEmpty)
        XCTAssertFalse(page().footer?.contains("Notifications are off") == true)
    }

    /// The answer of the evening's automation: nobody opens the app after it.
    func testTheShortcutSaysWhatStandsInTheWayFirst() async throws {
        let alarm = makeAlarm()
        XCTAssertEqual(alarm.readiness, "The smart wake alarm is off.")
        alarm.save(settings(everyDay))
        await settle(alarm)
        XCTAssertTrue(alarm.readiness.hasPrefix("The strap isn't connected."), alarm.readiness)
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertTrue(alarm.readiness.hasPrefix("Ready."), alarm.readiness)
        strap.batteryPercent = 15
        await pass(alarm, until: now.addingTimeInterval(2))
        XCTAssertTrue(alarm.readiness.hasPrefix("Charge the strap."), alarm.readiness)
        strap.charging = true
        await pass(alarm, until: now.addingTimeInterval(2))
        XCTAssertTrue(alarm.readiness.hasPrefix("Put the strap on."), alarm.readiness)

        alarm.save(settings(everyDay, window: 0))
        await settle(alarm)
        XCTAssertTrue(alarm.readiness.hasSuffix("never before."), alarm.readiness)
        now = try date(21, 12)
        alarm.save(settings(everyDay))
        await settle(alarm)
        XCTAssertTrue(alarm.readiness.hasPrefix("Too early"), alarm.readiness)
    }

    func testAMorningTheAppSleptThroughIsRecorded() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        now = try date(22, 9)
        let next = makeAlarm()
        next.refresh("app opened")
        XCTAssertEqual(next.mornings.map(\.deadline), [try date(22, 7)])
        XCTAssertEqual(next.mornings.first?.outcome, .couldNotFollow(.notRunning))
        next.refresh("app opened")
        XCTAssertEqual(next.mornings.count, 1)
        withExtendedLifetime(alarm) {}
    }

    /// Closed on Monday evening and opened again on Wednesday morning.
    func testEveryMorningTheAppSleptThroughIsRecorded() async throws {
        let alarm = makeAlarm()
        alarm.save(settings([2, 3, 4]))
        now = try date(23, 7, 10)
        let next = makeAlarm()
        next.refresh("app opened")
        XCTAssertEqual(next.mornings.map(\.deadline), [try date(23, 7), try date(22, 7)])
        XCTAssertTrue(next.mornings.allSatisfy { $0.outcome == .couldNotFollow(.notRunning) })
        XCTAssertEqual(SmartAlarmStory.tell(next.snapshot, at: now, calendar: calendar).face, .morning, "last night is news")
        withExtendedLifetime(alarm) {}
    }

    /// Skipped, and the app not opened until the day after: that morning nobody was meant to follow.
    func testASkippedMorningIsNotOneTheAppSleptThrough() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay))
        alarm.skip(try date(23, 7))
        now = try date(24, 7, 10)
        let next = makeAlarm()
        next.refresh("app opened")
        XCTAssertEqual(next.mornings.map(\.deadline), [try date(24, 7), try date(22, 7)])
        XCTAssertNil(next.settings.skipping)
        withExtendedLifetime(alarm) {}
    }

    func testANightThatEndedWithTheAppLeavesItsRecord() async throws {
        let first = try await nightRunning(settings(everyDay))
        await pass(first, until: try date(22, 6, 50))
        now = try date(22, 9)
        let second = makeAlarm()
        second.refresh("app opened")
        XCTAssertEqual(second.mornings.count, 1)
        XCTAssertGreaterThan(second.mornings.first?.heardSeconds ?? 0, 200)
        XCTAssertFalse(second.hold.holds(at: now))
        XCTAssertFalse(awake.isOn, "nothing to stay awake for after it")
    }

    // MARK: Trying it

    func testTryingItVibratesForSixSeconds() async throws {
        let alarm = makeAlarm()
        let without = await alarm.tryOnStrap()
        XCTAssertFalse(without, "no strap")
        alarm.save(settings(everyDay))
        alarm.strapIsReady(strap)
        async let felt = alarm.tryOnStrap()
        for _ in 0..<100 where strap.calls.isEmpty { await Task.yield() }
        XCTAssertTrue(alarm.isTrying)
        strap.finishCall()
        let answered = await felt
        XCTAssertTrue(answered)
        XCTAssertFalse(alarm.isTrying)
        XCTAssertEqual(strap.calls, [SmartWakePattern.steady.sample])

        let at = alarm.tryOnPhone()
        await settle(alarm)
        XCTAssertEqual(at, now.addingTimeInterval(10))
        XCTAssertTrue(sounder.whens.contains(.once(at)))
        XCTAssertEqual(sounder.whens.subtracting([.once(at)]), weekly(everyDay, 422), "the real ones stay")
    }

    func testARehearsalLeavesTheRealAlarmAlone() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay, window: 0))
        alarm.strapIsReady(strap)
        await settle(alarm)
        now = try date(21, 22, 10, 20)
        alarm.startRehearsal()
        await settle(alarm)
        let own = try XCTUnwrap(slots["rehearsal"])
        XCTAssertEqual(own.held, SmartWakeStrapAlarm(minuteOfDay: 22 * 60 + 12, weekdays: []))
        XCTAssertEqual(alarm.rehearsal.phase, .waiting(.init(strapAt: try date(21, 22, 12), phoneAt: try date(21, 22, 13))))
        XCTAssertTrue(sounder.whens.contains(.once(try date(21, 22, 13))))
        XCTAssertTrue(awake.isOn)

        await pass(alarm, until: try date(21, 22, 13, 16))
        guard case .asking = alarm.rehearsal.phase else { return XCTFail("\(alarm.rehearsal.phase)") }
        XCTAssertNil(own.held, "its alarm is gone from the strap")
        alarm.rehearsal.answer(feltStrap: true, heardPhone: false)
        await settle(alarm)
        XCTAssertEqual(alarm.rehearsal.phase, .idle)
        XCTAssertEqual(alarm.rehearsal.lastAnswer?.isGood, false)
        XCTAssertEqual(try slot.held?.weekdays, everyDay)
        XCTAssertEqual(sounder.whens, weekly(everyDay, 422))
        XCTAssertEqual(makeAlarm().rehearsal.lastAnswer?.feltStrap, true)
    }

    /// "Only on time" needs no app once the strap has the alarm. Until then the iPhone's is the only one.
    func testAnAlarmTheStrapDoesNotHaveKeepsTheAppAwake() async throws {
        let alarm = makeAlarm()
        alarm.save(settings(everyDay, window: 0))
        await settle(alarm)
        XCTAssertTrue(awake.isOn)
        alarm.strapIsReady(strap)
        await settle(alarm)
        XCTAssertTrue(alarm.strapCovers)
        XCTAssertFalse(awake.isOn)
    }

    func testARehearsalTheStrapDoesNotConfirmFails() async throws {
        now = try date(21, 12)
        let alarm = makeAlarm()
        alarm.save(settings(everyDay, window: 0))
        await settle(alarm)
        alarm.startRehearsal()
        guard case .preparing(let plan) = alarm.rehearsal.phase else { return XCTFail("\(alarm.rehearsal.phase)") }
        let phoneAt = try XCTUnwrap(plan.phoneAt)
        await pass(alarm, until: plan.strapAt)
        XCTAssertEqual(alarm.rehearsal.phase, .failed)
        XCTAssertFalse(sounder.whens.contains(.once(phoneAt)))
        XCTAssertFalse(awake.isOn)
    }
}
