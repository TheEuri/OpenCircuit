import CoreBluetooth
import OpenCircuitKit
import XCTest
import ZeppKit
@testable import OpenCircuit

/// From the app's start to the alarm in the strap's own list, with everything in between as the app has it: the
/// connection, its session over the simulated strap, the alarm's controller and its slots. The other tests have a
/// stand-in or lines of their own for one of these, and stay green when the real ones no longer meet.
@MainActor
final class SmartAlarmWiringTests: XCTestCase {
    private var rig: StrapNightRig!
    private var connection: HelioConnection!
    /// What the app itself uses, put back afterwards.
    private var ownListener: (any SmartAlarmStrapListener)?

    override func setUp() async throws {
        rig = StrapNightRig("SmartAlarmWiringTests")
        connection = HelioConnection(keyStore: rig.keys, breadcrumbs: HelioBreadcrumbs(
            observability: ObservabilityStore(rig.defaults), defaults: rig.defaults))
        ownListener = HelioConnection.smartAlarmListener
        HelioConnection.smartAlarmListener = nil
    }

    override func tearDown() async throws {
        rig.close()
        rig = nil
        connection = nil
        HelioConnection.smartAlarmListener = ownListener
    }

    private func makeAlarm() -> SmartAlarmController {
        let rig = self.rig!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = rig.zone
        let utc = calendar
        return SmartAlarmController(.init(
            defaults: rig.defaults, clock: { rig.now }, calendar: { utc }, strapInUse: { true }, bedtime: { nil },
            slot: { SmartAlarmStrapSlot(name: $0, defaults: rig.defaults, clock: { rig.now }, calendar: { utc }) },
            sounder: FakeSounder(), awake: FakeAwake(), noticeCenter: FakeNoticeCenter(),
            nights: SmartAlarmNights(defaults: rig.defaults, folder: URL.temporaryDirectory.appending(path: "SmartAlarmWiringTests")),
            syncAfterNight: {}, ticksByItself: false))
    }

    /// As the app does it: a new link is a new session, handed over before its setup.
    private func bringStrap() {
        rig.connect(settle: false)
        connection.installSessionForTesting(rig.session)
        rig.transport.drain()
    }

    /// Slot by slot, as the strap itself has it.
    private var onTheStrap: [SmartWakeStrapAlarm] {
        rig.strap.alarmRecords.sorted { $0.key < $1.key }.compactMap { ZeppAlarm.parse(record: $0.value[...]) }
            .map { SmartWakeStrapAlarm($0) }
    }

    private func noon(_ weekdays: Set<Int>) -> SmartWakeStrapAlarm { .init(minuteOfDay: 12 * 60, weekdays: weekdays) }

    /// It is Sunday, 22:00, and the alarm is for noon: too early for a night, so only alarms are sent.
    func testFromTheAppsStartToTheStrapsOwnList() async {
        let alarm = makeAlarm()
        alarm.appLaunched()
        bringStrap()
        var settings = SmartWakeSettings(isOn: true, minuteOfDay: 12 * 60, weekdays: [2, 3, 4, 5, 6])
        alarm.save(settings)
        rig.transport.drain()
        XCTAssertEqual(onTheStrap, [noon([2, 3, 4, 5, 6])])
        XCTAssertEqual(alarm.slot.state, .saved(checkedAt: rig.now))
        XCTAssertTrue(alarm.strapCovers)

        alarm.skip()
        rig.transport.drain()
        XCTAssertEqual(onTheStrap, [noon([3, 4, 5, 6])], "not tomorrow, a Monday")

        alarm.startRehearsal()
        rig.transport.drain()
        XCTAssertEqual(onTheStrap.count, 2, "the test has a slot of its own")
        XCTAssertEqual(alarm.rehearsal.slot.state, .saved(checkedAt: rig.now))
        alarm.cancelRehearsal()
        rig.transport.drain()
        XCTAssertEqual(onTheStrap, [noon([3, 4, 5, 6])])

        // Turned off with the strap away, it goes at the next connection.
        connection.centralStateChanged(.poweredOff)
        settings.isOn = false
        alarm.save(settings)
        XCTAssertEqual(alarm.slot.state, .waitingForStrap)
        XCTAssertEqual(onTheStrap, [noon([3, 4, 5, 6])])
        bringStrap()
        XCTAssertEqual(onTheStrap, [])
        XCTAssertEqual(alarm.slot.state, .none)
        XCTAssertEqual(rig.strap.failures, [])
        await alarm.phone.settled()
        await alarm.notices.settled()
    }

    /// The calls no test can make: they belong to the app's own start, to a change of device and to Bluetooth. Should a
    /// merge lose one of them, every other test stays green.
    func testTheAppMakesTheCallsThatNoTestCan() throws {
        let launched = "SmartAlarmController.shared.appLaunched()", connects = "HelioConnection.shared.reconnectKnown()"
        let calls = [
            (file: "AppDelegate.swift", from: "didFinishLaunchingWithOptions", call: launched, before: connects),
            (file: "Wearable/ActiveDeviceChoice.swift", from: "static func activate(", call: launched, before: connects),
            (file: "Wearable/ActiveDeviceChoice.swift", from: "static func activate(",
             call: "SmartAlarmController.shared.strapIsPutAside()", before: "HelioConnection.shared.disconnect()"),
            (file: "Helio/HelioConnection.swift", from: "func makeSession(", call: "prepareForSmartAlarm(session)",
             before: "session.start()"),
        ]
        for (file, from, call, before) in calls {
            let code = try String(contentsOf: CatalogSource.ios.appending(path: "OpenCircuit/\(file)"), encoding: .utf8)
                .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            let start = try XCTUnwrap(code.range(of: from), "\(file): \(from)").upperBound
            let end = try XCTUnwrap(code.range(of: before, range: start..<code.endIndex), "\(file): \(before)").lowerBound
            XCTAssertTrue(code[start..<end].contains(call), "\(file): \(call) before \(before)")
        }
    }
}
