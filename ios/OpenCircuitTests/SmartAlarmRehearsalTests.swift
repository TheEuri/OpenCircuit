import OpenCircuitKit
import XCTest
@testable import OpenCircuit

/// The alarm's test from Start to the answer: the iPhone has a part in it only when it goes off in the morning too, and
/// a test nobody answers ends by itself.
@MainActor
final class SmartAlarmRehearsalTests: XCTestCase {
    /// Twenty seconds into a minute: the next full minute that leaves the strap enough time begins 100 s later.
    private let start = Date(timeIntervalSinceReferenceDate: 819_999_980)
    private var now = Date()
    private var defaults = UserDefaults.standard
    private var sounder = FakeSounder()
    private var slots: [String: FakeAlarmSlot] = [:]
    private var strap = FakeAlarmStrap { Date() }

    override func setUp() async throws {
        let suite = "SmartAlarmRehearsalTests"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        now = start
        sounder = FakeSounder()
        slots = [:]
        strap = FakeAlarmStrap { [unowned self] in self.now }
    }

    // MARK: Helpers

    /// An alarm for every day, saved, with the strap there.
    private func makeAlarm(phoneRings: Bool = true) async -> SmartAlarmController {
        let alarm = SmartAlarmController(.init(
            defaults: defaults, clock: { self.now }, strapInUse: { true }, bedtime: { nil },
            slot: { name in
                let slot = self.slots[name] ?? FakeAlarmSlot { self.now }
                self.slots[name] = slot
                return slot
            },
            sounder: sounder, awake: FakeAwake(), noticeCenter: FakeNoticeCenter(),
            nights: SmartAlarmNights(defaults: defaults, folder: URL.temporaryDirectory.appending(path: "SmartAlarmRehearsalTests")),
            syncAfterNight: {}, ticksByItself: false))
        var settings = SmartWakeSettings(isOn: true, weekdays: Set(1...7))
        settings.phoneRings = phoneRings
        alarm.save(settings)
        alarm.strapIsReady(strap)
        await settle(alarm)
        return alarm
    }

    private func settle(_ alarm: SmartAlarmController) async {
        for _ in 0..<4 { await Task.yield() }
        await alarm.phone.settled()
    }

    /// What the page does when Start is tapped.
    private func startTest(_ alarm: SmartAlarmController) async {
        if alarm.settings.phoneRings { _ = await alarm.actions.askForAlarms() }
        alarm.actions.startRehearsal()
        await settle(alarm)
    }

    private func pass(_ alarm: SmartAlarmController, until end: Date) {
        while now < end {
            now += 1
            alarm.tick()
        }
    }

    // MARK: The iPhone's part

    func testAnIPhoneThatStaysSilentInTheMorningHasNoPartInTheTest() async {
        let alarm = await makeAlarm(phoneRings: false)
        await startTest(alarm)
        let plan = SmartAlarmRehearsal.Plan(strapAt: start + 100, phoneAt: nil)
        XCTAssertEqual(alarm.snapshot.rehearsal, .waiting(plan))
        XCTAssertTrue(sounder.whens.isEmpty, "\(sounder.whens)")
        pass(alarm, until: start + 169)
        XCTAssertEqual(alarm.snapshot.rehearsal, .waiting(plan), "the strap may still be vibrating")
        pass(alarm, until: start + 170)
        XCTAssertEqual(alarm.snapshot.rehearsal, .asking(plan))
        XCTAssertNil(slots["rehearsal"]?.held, "its alarm is gone from the strap")
        alarm.actions.answerRehearsal(true, nil)
        XCTAssertEqual(alarm.snapshot.rehearsal, .idle)
        XCTAssertEqual(alarm.snapshot.lastRehearsal?.isGood, true, "all there was to notice")
    }

    func testAnIPhoneThatIOSKeepsSilentHasNoPartEither() async {
        sounder.answer = .denied
        let alarm = await makeAlarm()
        await startTest(alarm)
        XCTAssertEqual(alarm.snapshot.rehearsal, .waiting(.init(strapAt: start + 100, phoneAt: nil)))
        pass(alarm, until: start + 170)
        alarm.actions.answerRehearsal(false, nil)
        XCTAssertEqual(alarm.snapshot.lastRehearsal?.isGood, false, "the strap was not felt")
    }

    func testTheIPhoneIsPartOfItOnceTheQuestionWasAnsweredWithYes() async {
        sounder.answer = .notAsked
        let alarm = await makeAlarm()
        XCTAssertEqual(alarm.snapshot.phoneState, .notAllowed(.notAsked))
        await startTest(alarm)
        let plan = SmartAlarmRehearsal.Plan(strapAt: start + 100, phoneAt: start + 160)
        XCTAssertEqual(alarm.snapshot.rehearsal, .waiting(plan))
        XCTAssertTrue(sounder.whens.contains(.once(start + 160)))
        pass(alarm, until: start + 174)
        XCTAssertEqual(alarm.snapshot.rehearsal, .waiting(plan))
        pass(alarm, until: start + 175)
        XCTAssertEqual(alarm.snapshot.rehearsal, .asking(plan))
        alarm.actions.answerRehearsal(true, false)
        XCTAssertEqual(alarm.snapshot.lastRehearsal?.isGood, false)
    }

    /// Written before the iPhone could be left out.
    func testWhatAnOlderVersionStoredIsStillRead() throws {
        let plan = try JSONDecoder().decode(SmartAlarmRehearsal.Plan.self, from: Data(#"{"strapAt":820000080,"phoneAt":820000140}"#.utf8))
        XCTAssertEqual(plan, .init(strapAt: start + 100, phoneAt: start + 160))
        let answer = try JSONDecoder().decode(SmartAlarmRehearsal.Answer.self, from: Data(#"{"at":820000200,"feltStrap":true,"heardPhone":false}"#.utf8))
        XCTAssertEqual(answer, .init(at: start + 220, feltStrap: true, heardPhone: false))
        XCTAssertFalse(answer.isGood)
        let alone = SmartAlarmRehearsal.Answer(at: start, feltStrap: true, heardPhone: nil)
        XCTAssertEqual(try JSONDecoder().decode(SmartAlarmRehearsal.Answer.self, from: JSONEncoder().encode(alone)), alone)
    }

    // MARK: No room on the strap

    /// The real alarm may be one of the ten, and safe. Waiting makes no room for the test's.
    func testAFullStrapEndsTheTestAtOnce() async {
        let alarm = await makeAlarm()
        slots["rehearsal"]?.isFull = true
        await startTest(alarm)
        XCTAssertEqual(alarm.snapshot.rehearsal, .strapFull)
        XCTAssertFalse(sounder.whens.contains(.once(start + 160)), "nothing goes off")
        XCTAssertFalse(alarm.rehearsal.isRunning)

        slots["rehearsal"]?.isFull = false
        await startTest(alarm)
        XCTAssertEqual(alarm.snapshot.rehearsal, .waiting(.init(strapAt: start + 100, phoneAt: start + 160)), "one was deleted")
    }

    // MARK: Nobody answers

    func testATestNobodyAnswersEndsByItself() async {
        let alarm = await makeAlarm()
        await startTest(alarm)
        pass(alarm, until: start + 175)
        now = start + 160 + 1799
        alarm.tick()
        guard case .asking = alarm.snapshot.rehearsal else { return XCTFail("half an hour to answer: \(alarm.snapshot.rehearsal)") }
        now += 1
        alarm.tick()
        XCTAssertEqual(alarm.snapshot.rehearsal, .idle)
        XCTAssertNil(alarm.snapshot.lastRehearsal, "no answer is no result")
    }

    /// Nothing ticks while the app is suspended. The page must not open with last night's question, nor with last
    /// night's failure.
    func testTheNextEveningStartsFresh() async {
        let alarm = await makeAlarm()
        await startTest(alarm)
        pass(alarm, until: start + 175)
        now = start + 86_400
        alarm.cameToFront()
        XCTAssertEqual(alarm.snapshot.rehearsal, .idle)

        slots["rehearsal"]?.confirms = false
        await startTest(alarm)
        // Ten seconds before the strap's minute it is too late to store anything.
        pass(alarm, until: now + 90)
        XCTAssertEqual(alarm.snapshot.rehearsal, .failed)
        now += 1799
        alarm.cameToFront()
        XCTAssertEqual(alarm.snapshot.rehearsal, .failed, "whoever still waits for it has to know")
        now += 1
        alarm.cameToFront()
        XCTAssertEqual(alarm.snapshot.rehearsal, .idle)
    }
}
