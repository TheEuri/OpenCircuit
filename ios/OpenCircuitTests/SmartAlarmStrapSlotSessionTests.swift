import OpenCircuitKit
import XCTest
import ZeppKit
@testable import OpenCircuit

/// The smart wake alarm's slot beside Shortcuts' alarm and the Alarms screen, all three on one real `HelioSession`
/// over the simulated strap. Every key, id and time here is made up.
@MainActor
final class SmartAlarmStrapSlotSessionTests: XCTestCase {
    private var rig: StrapNightRig!
    private var shortcuts: StrapWakeAlarmApplier!
    private var slot: SmartAlarmStrapSlot!
    /// 6:30 on weekdays.
    private let alarm = SmartWakeStrapAlarm(minuteOfDay: 390, weekdays: [2, 3, 4, 5, 6])

    override func setUp() {
        super.setUp()
        startOver()
    }

    override func tearDown() {
        rig.close()
        super.tearDown()
    }

    private func startOver() {
        rig?.close()
        rig = StrapNightRig("SmartAlarmStrapSlotSessionTests")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = rig.zone
        shortcuts = StrapWakeAlarmApplier(store: StrapWakeAlarmStore(defaults: rig.defaults),
                                          now: { [unowned self] in self.rig.now }, calendar: utc)
        slot = SmartAlarmStrapSlot(defaults: rig.defaults, clock: { [unowned self] in self.rig.now }, calendar: { [utc] in utc })
    }

    /// What the alarm's controller does with a strap that is ready.
    private func attach(to session: HelioSession) {
        session.smartAlarmEditorObserver = { [weak self] event in self?.slot.editorSaid(event) }
        session.onSmartAlarmSetupRead = { [weak self] in self?.slot.setupRead() }
        slot.attach(to: session)
    }

    private func want(_ alarm: SmartWakeStrapAlarm?) {
        slot.want(alarm, quietUntil: nil, expires: nil)
        rig.transport.drain()
    }

    private func ask(_ kind: StrapWakeAlarmRequest.Kind) {
        shortcuts.store.pending = StrapWakeAlarmRequest(kind, strapID: StrapNightRig.strapID, madeAt: rig.now)
    }

    func testShortcutsAndTheSmartAlarmEachHaveTheirOwn() async {
        for announces in [false, true] {
            startOver()
            rig.strap.announcesAlarmChanges = announces
            let session = rig.connect()
            shortcuts.attach(to: session)
            attach(to: session)
            await rig.settle()   // it is told of the list that setup read
            rig.transport.drain()
            XCTAssertEqual(slot.state, .none)

            want(alarm)
            XCTAssertEqual(slot.state, .saved(checkedAt: rig.now))
            XCTAssertEqual(rig.strap.alarmRecords.keys.sorted(), [0])

            // The same alarm from Shortcuts: were it to lean on ours, it would go when the smart alarm is turned off.
            ask(.set(StrapWakeAlarmTime(hour: 6, minute: 30, days: .weekdays)))
            XCTAssertEqual(shortcuts.applyPending(on: session), .writing)
            rig.transport.drain()
            XCTAssertEqual(shortcuts.store.managed?.slot, 1)
            XCTAssertEqual(slot.state, .saved(checkedAt: rig.now))

            want(nil)
            XCTAssertEqual(slot.state, .none)
            XCTAssertEqual(rig.strap.alarmRecords.keys.sorted(), [1])
            XCTAssertEqual(shortcuts.store.managed?.slot, 1)

            // And the other way round.
            want(alarm)
            ask(.clear)
            XCTAssertEqual(shortcuts.applyPending(on: session), .writing)
            rig.transport.drain()
            XCTAssertNil(shortcuts.store.managed)
            XCTAssertEqual(rig.strap.alarmRecords.keys.sorted(), [0])
            XCTAssertEqual(slot.state, .saved(checkedAt: rig.now))
            XCTAssertEqual(slot.held, alarm)
        }
    }

    func testBothHaveSomethingForTheSameConnection() {
        ask(.set(StrapWakeAlarmTime(hour: 9, minute: 0, days: .weekend)))
        slot.want(alarm, quietUntil: nil, expires: nil)
        let session = rig.connect(settle: false)
        shortcuts.attach(to: session)
        for _ in 0..<500 where rig.strap.alarmCommands.count < 2 { rig.transport.drain(1) }
        XCTAssertEqual(session.alarmEditor?.isBusy, true, "setup has read the list, and Shortcuts' write is out")
        attach(to: session)
        XCTAssertEqual(slot.state, .saving)
        rig.transport.drain()
        XCTAssertNil(shortcuts.store.pending)
        XCTAssertEqual(shortcuts.store.managed?.slot, 0)
        XCTAssertEqual(slot.state, .saved(checkedAt: rig.now))
        XCTAssertEqual(SmartAlarmStrapSlot.ownedSlots(strapID: StrapNightRig.strapID, defaults: rig.defaults), [1])
        XCTAssertEqual(rig.strap.alarmCommands.filter { $0 != ZeppAlarmCommand.readAll }.count, 2)
    }

    func testDeletedOnTheAlarmsScreen() {
        let session = rig.connect()
        attach(to: session)
        want(alarm)
        XCTAssertNil(session.deleteAlarm(slot: 0))
        rig.transport.drain()
        XCTAssertEqual(slot.state, .changedElsewhere)
        XCTAssertNil(slot.held)
        slot.writeAgain()
        rig.transport.drain()
        XCTAssertEqual(slot.state, .saved(checkedAt: rig.now))
        XCTAssertEqual(slot.held, alarm)
    }

    func testALinkThatDropsWithTheAlarmOnItsWay() {
        attach(to: rig.connect())
        slot.want(alarm, quietUntil: nil, expires: nil)
        for _ in 0..<500 where rig.strap.alarmRecords.isEmpty { rig.transport.drain(1) }
        XCTAssertEqual(rig.strap.alarmRecords.count, 1, "the strap has it, and couldn't say so")
        rig.drop()
        slot.detach()
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertNil(slot.held)
        attach(to: rig.connect())
        rig.transport.drain()
        XCTAssertEqual(slot.state, .saved(checkedAt: rig.now))
        XCTAssertEqual(rig.strap.alarmCommands.filter { $0[0] == 0x03 }.count, 1)
    }
}
