import XCTest
import OpenCircuitKit
import ZeppKit
@testable import OpenCircuit

/// "Vibrate Wearable" on a strap that Zepp shares (`StrapNightRig`): what it says when the strap takes no login. The
/// actions themselves are in `WearableShortcutTests`.
@MainActor
final class HelioSmartAlarmShortcutTests: XCTestCase {
    private var rig: StrapNightRig!
    private var session: HelioSession { rig.session }

    @MainActor
    private final class Link: ShortcutStrapLink {
        let session: HelioSession?
        let endedBusy = false
        init(_ session: HelioSession) { self.session = session }
        func connectForShortcut() -> Bool { true }
    }

    override func setUp() async throws { rig = StrapNightRig("shortcut") }
    override func tearDown() async throws {
        rig.close()
        rig = nil
    }

    private func vibrate() async -> WearableShortcutResult {
        let rig = self.rig!
        let link = Link(session)
        return await WearableShortcuts(WearableShortcutEnvironment(
            device: { .helioStrap }, savedStrapID: { StrapNightRig.strapID }, strapKey: { .saved }, strapLink: { link },
            ringSaved: { false }, ringGeneration: { nil }, ringLink: { UntouchedRingLink() },
            ringAlarm: { RingAlarmController(defaults: rig.defaults) },
            applier: StrapWakeAlarmApplier(store: StrapWakeAlarmStore(defaults: rig.defaults), now: { rig.now }),
            now: { rig.now }, pause: { rig.pass(0.25) }, isCancelled: { false })).vibrate(times: 1)
    }

    /// The strap took this key once, so the session goes on trying, minutes apart by now.
    func testAStrapThatGoesOnRefusingTheKeySaysSo() async {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1000
        rig.connect()
        rig.pass(120)
        let left = rig.strap.loginsToRefuse, start = rig.now
        let result = await vibrate()
        XCTAssertEqual(result.outcome, "unreachable: key rejected")
        XCTAssertTrue(result.dialog.contains("rejected its key"), result.dialog)
        XCTAssertEqual(rig.strap.loginsToRefuse, left - 1, "after a try of its own")
        XCTAssertLessThan(rig.now.timeIntervalSince(start), 1)
    }

    func testAnActionLogsInAtOnce() async {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1000
        rig.connect()
        rig.pass(120)
        rig.strap.loginsToRefuse = 0
        let result = await vibrate()
        XCTAssertEqual(result.outcome, "vibrated 1")
    }

    /// Zepp logged in, so the motor needs a new login, and that one gets no answer.
    func testAVibrationThatGetsNoLoginIsNotReportedAsOne() async {
        rig.connect()
        rig.link.zeppLogsIn()
        rig.pass(2)
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        let result = await vibrate()
        XCTAssertEqual(result.outcome, "login didn't work")
        XCTAssertEqual(result.dialog, session.motorNotice, "the app says the same")
        XCTAssertFalse(rig.motor.contains(0x03))
    }

    func testAStrapThatAnswersNoLoginIsBusyAndNotOutOfRange() async {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        rig.connect()
        let start = rig.now
        let result = await vibrate()
        XCTAssertEqual(result.outcome, "unreachable: busy")
        XCTAssertEqual(rig.now.timeIntervalSince(start), WearableShortcuts.reachTimeout, accuracy: 0.3)
    }
}
