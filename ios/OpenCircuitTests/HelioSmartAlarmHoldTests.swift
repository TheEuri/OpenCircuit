import CoreBluetooth
import UIKit
import XCTest
import OpenCircuitKit
import ZeppKit
@testable import OpenCircuit

// Who may touch the strap's link during the night of the smart wake alarm (`SmartAlarmLinkHold`), what the
// connection tells the alarm, how a strap that Zepp holds is found, and what is remembered about the key. The syncs
// that go through `HelioSession.syncHistory` are in `HelioSessionSmartAlarmTests`.

/// `HelioBackgroundLink` that counts whatever a run does to the link.
@MainActor
private final class HeldLink: HelioBackgroundLink {
    var session: HelioSession?
    var endedBusyAt: Date?
    func clearBusyLatch() { endedBusyAt = nil }
    var strapTimeline: SyncDeviceID? = .timeline(for: .zeppOS(model: "Helio Strap"), identityID: StrapNightRig.strapID)
    var activeBackgroundRuns = 0
    var backgroundRunAdoptsNewSessions = false
    var pendingNightsFinalization: Date?
    var activeRun: HelioActiveRun?
    var handOver: HelioHandOver?
    /// Connects, disconnects and re-arms.
    private(set) var touches: [String] = []
    func connectForBackground() -> Bool { touches.append("connect"); return true }
    func disconnectForBackground(cancelNow: Bool) { touches.append("disconnect") }
    func rearmAfterTeardown() { touches.append("rearm") }
    func noteBackgroundRunStarted(at date: Date) {}

    init(_ session: HelioSession? = nil) { self.session = session }
}

// MARK: - Background runs, wakes and teardowns

@MainActor
final class HelioSmartAlarmHoldTests: XCTestCase {
    private var rig: StrapNightRig!
    private var session: HelioSession { rig.session }

    override func setUp() async throws { rig = StrapNightRig("hold") }
    override func tearDown() async throws {
        rig.close()
        rig = nil
    }

    private func service(_ link: HeldLink, pause: @escaping @MainActor () async -> Void = {}) -> HelioBackgroundSyncService {
        HelioBackgroundSyncService(
            link: link, keyStore: rig.keys, observability: ObservabilityStore(rig.defaults), flush: { _, _, _, _ in nil },
            now: { [unowned self] in self.rig.now }, pause: pause, grace: {}, appIsActive: { false },
            smartAlarmHoldsStrap: { [unowned self] in self.rig.hold.holds(at: self.rig.now) })
    }

    func testABackgroundRunDuringTheNightTouchesNothing() async {
        rig.takeHold(window: 3600, deadline: 7200)
        rig.connect(inBackground: true)
        session.startNightHeartRate()
        rig.pass(5)
        let link = HeldLink(session)
        let sent = rig.strap.receivedEndpoints.count

        let run = await service(link).run(kind: .appRefresh, timeout: 30, wake: .healthDelivery)
        XCTAssertEqual(run.ending, .smartAlarmHoldsStrap)
        XCTAssertTrue(run.success, "the strap is busy, nothing failed")
        XCTAssertTrue(run.detail.contains("the smart wake alarm holds the strap"))
        XCTAssertTrue(run.breadcrumb(kind: .appRefresh).contains("ending=smartAlarmHoldsStrap"))
        XCTAssertEqual(link.touches, [])
        XCTAssertEqual(rig.strap.receivedEndpoints.count, sent, "not a byte")
        rig.pass(5)
        XCTAssertEqual(session.nightStream, .reading)
        XCTAssertEqual(rig.starts, 1)
    }

    func testWithoutAHoldTheSameRunSyncs() async {
        rig.connect(inBackground: true)
        let link = HeldLink(session)
        let run = await service(link, pause: { [unowned self] in self.rig.pass(1) }).run(kind: .appRefresh, timeout: 30)
        XCTAssertEqual(run.ending, .synced)
        XCTAssertFalse(rig.strap.fetchStarts.isEmpty)
    }

    /// The Sleep card takes the first sync after waking up for the one that should have brought the night.
    func testARunThatTheNightTurnsAwayIsNotASync() async {
        let log = ObservabilityStore(rig.defaults)
        rig.connect(inBackground: true)
        _ = await service(HeldLink(session), pause: { [unowned self] in self.rig.pass(1) }).run(kind: .appRefresh, timeout: 30)
        let synced = log.lastSuccessfulSync, entries = log.records().count
        XCTAssertNotNil(synced, "this one was")

        rig.takeHold(window: 3600, deadline: 7200)
        let run = await service(HeldLink(session)).run(kind: .sleepFocus, timeout: 30)
        XCTAssertEqual(run.ending, .smartAlarmHoldsStrap)
        XCTAssertEqual(log.lastSuccessfulSync, synced)
        XCTAssertEqual(log.records().count, entries)
        XCTAssertTrue(log.metricRecords().contains { $0.detail.contains("ending=smartAlarmHoldsStrap") }, "but it is written down")
    }

    /// Nothing has synced since bedtime, on purpose.
    func testALateSyncIsNoNewsDuringTheNight() {
        let log = ObservabilityStore(rig.defaults)
        rig.defaults.set(ActiveDeviceChoice.helioStrap.rawValue, forKey: ActiveDeviceChoiceStore.key)
        log.recordSyncOutcome(kind: .foreground, success: true, detail: nil, at: rig.now)
        rig.takeHold(window: 7 * 3600, deadline: 8 * 3600)
        func due(after hours: Double) -> [SyncAlert] {
            LocalAlertCenter(store: log).alertsToFire(now: rig.now.addingTimeInterval(hours * 3600), batteryPercent: 10,
                                                      healthAuthorized: true)
        }
        XCTAssertEqual(due(after: 7.8), [.lowBattery], "the rest is still said")
        XCTAssertEqual(due(after: 8.5), [.notSynced, .lowBattery], "after the night it is news again")
        rig.defaults.set(ActiveDeviceChoice.ringConn.rawValue, forKey: ActiveDeviceChoiceStore.key)
        XCTAssertEqual(due(after: 7.8), [.notSynced, .lowBattery], "and always with a ring")
    }

    /// The run waits for the strap's setup when the night takes the strap.
    func testARunInFlightEndsWithoutATeardownWhenTheNightBegins() async {
        rig.connect(inBackground: true, settle: false)
        let link = HeldLink(session)
        let run = await service(link, pause: { [unowned self] in self.rig.takeHold(window: 3600, deadline: 7200) })
            .run(kind: .processing, timeout: 60, wake: .processing)
        XCTAssertEqual(run.ending, .smartAlarmHoldsStrap)
        XCTAssertEqual(link.touches, [])
        XCTAssertFalse(session.backgroundRunOwnsSyncs, "handed back to its own hooks")
        XCTAssertEqual(link.activeBackgroundRuns, 0)
    }

    func testASyncThatARunStartedGivesWayToTheNight() async {
        rig.connect(inBackground: true)
        rig.transport.holdsHistoryBack = true
        let link = HeldLink(session)
        let run = await service(link, pause: { [unowned self] in
            XCTAssertEqual(self.session.phase, .syncing)
            self.rig.takeHold(window: 3600, deadline: 7200)
            self.session.startNightHeartRate()
        }).run(kind: .processing, timeout: 60, wake: .processing)
        XCTAssertEqual(run.ending, .smartAlarmHoldsStrap)
        XCTAssertEqual(link.touches, [])
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.lastSyncResult?.interrupted, true)
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake)
    }

    /// It asks the hold of the app itself, with the time of the day: there is nothing to inject.
    func testAnExpiryDuringTheNightLeavesTheLinkAlone() {
        rig.connect(inBackground: true)
        session.startNightHeartRate()
        rig.pass(5)
        let link = HeldLink(session)
        let hold = SmartAlarmLinkHold()
        let before = hold.times
        defer { if let before { hold.take(before) } else { hold.release() } }

        hold.take(.init(until: Date().addingTimeInterval(7500), windowStart: Date().addingTimeInterval(3600),
                        deadline: Date().addingTimeInterval(7200)))
        link.tearDownForExpiry()
        XCTAssertEqual(link.touches, [])
        XCTAssertTrue(session.liveHeartRateRunning)

        hold.release()
        link.tearDownForExpiry()
        XCTAssertEqual(link.touches, ["disconnect", "rearm"], "without a night, as always")
    }

    func testEveryWakeSkipsDuringTheNight() {
        func action(_ wake: HelioWake, inFront: Bool, held: Bool) -> HelioWakePolicy.Action {
            HelioWakePolicy.action(for: wake, strapChosen: true, appIsActive: inFront, runActive: false, lastCompletedSync: nil,
                                   lastBackgroundRunStart: nil, now: rig.now, smartAlarmHoldsStrap: held)
        }
        for wake in [HelioWake.reconnect, .restoration, .idleTraffic, .strapEvent, .healthDelivery] {
            for inFront in [false, true] {
                XCTAssertEqual(action(wake, inFront: inFront, held: true), .skip(HelioWakePolicy.smartAlarmHoldsStrapReason),
                               "\(wake), in front \(inFront)")
            }
            XCTAssertEqual(action(wake, inFront: false, held: false), .catchUp, "\(wake)")
        }
    }

    /// The night's own frames are no wake.
    func testTheTrafficOfTheNightIsNotAWake() {
        var gate = HelioIdleTrafficGate()
        XCTAssertFalse(gate.shouldCheck(now: rig.now, appIsActive: false, syncing: false, runActive: false, smartAlarmHoldsStrap: true))
        XCTAssertNil(gate.lastCheck)
        XCTAssertTrue(gate.shouldCheck(now: rig.now, appIsActive: false, syncing: false, runActive: false))
    }

    func testTheCoordinatorRunsNothingDuringTheNight() {
        var runs = 0, done = 0
        var notes: [String] = []
        let coordinator = HelioWakeCoordinator(.init(
            strapChosen: { true }, appIsActive: { false }, runActive: { false }, state: HelioWakeState(rig.defaults),
            now: { [unowned self] in self.rig.now }, syncInForeground: { runs += 1 }, beginAssertion: { _ in 1 },
            endAssertion: { _ in }, run: { _ in runs += 1; return nil }, expire: { runs += 1 }, afterRun: { _ in },
            note: { _, text in notes.append(text) }, smartAlarmHoldsStrap: { true }))
        for wake in [HelioWake.reconnect, .restoration, .idleTraffic, .strapEvent, .healthDelivery] {
            coordinator.wake(wake) { done += 1 }
        }
        XCTAssertEqual(runs, 0)
        XCTAssertEqual(done, 5, "whoever waits is always told")
        XCTAssertEqual(notes.count, 5)
        XCTAssertTrue(notes.allSatisfy { $0.contains(HelioWakePolicy.smartAlarmHoldsStrapReason) })
    }

    // MARK: Opening the app

    /// The sync that opening the app starts takes the stream away for a moment, but never in the window.
    func testOpeningTheAppSyncsDuringTheNightUntilTheWindow() {
        rig.takeHold(window: 60, deadline: 1800)
        rig.connect(inBackground: true)
        session.startNightHeartRate()
        rig.pass(5)
        rig.transport.holdsHistoryBack = true
        var gate = HelioActivationSync()
        HelioConnection.becameActive(session, gate: &gate, lastCompletedSync: nil, now: rig.now)
        XCTAssertEqual(session.phase, .syncing)
        rig.transport.holdsHistoryBack = false
        rig.pass(1)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.liveHeartRateOwner, .smartWake)

        rig.pass(60)
        gate = HelioActivationSync()
        let starts = rig.starts
        HelioConnection.becameActive(session, gate: &gate, lastCompletedSync: nil, now: rig.now)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(gate.lastStarted, "it doesn't count as a try")
        XCTAssertEqual(rig.starts, starts)
        XCTAssertEqual(session.nightStream, .reading)
    }

    func testAMeasureStillKeepsThatSyncOut() {
        rig.connect()
        session.startNightHeartRate()
        XCTAssertFalse(session.streamKeepsSyncOut)
        session.startLiveHeartRate(duration: StrapLiveHeartRate.duration)
        XCTAssertTrue(session.streamKeepsSyncOut, "the person is looking at it")
    }

    // MARK: Zepp keeps the strap from answering

    /// Without a hold this ends as "busy" and rests for 20 minutes. That would be the end of the night.
    func testAStrapThatDoesNotAnswerDuringTheNightIsNotGivenUp() {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.takeHold(window: 3600, deadline: 7200)
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        rig.connect(inBackground: true)
        XCTAssertFalse(session.startNightHeartRate())
        rig.pass(60)
        XCTAssertEqual(session.phase, .authenticating)
        XCTAssertNil(session.busyReason)
        XCTAssertTrue(session.isLinkConnected)
        XCTAssertEqual(session.nightStream, .waiting)
        rig.strap.losesReply = nil
        XCTAssertTrue(rig.pass(atMost: 30) { self.session.nightStream == .reading })
    }

    // MARK: A strap that takes no login

    /// By now the tries are minutes apart. The run has one of its own, and then nothing to wait for.
    func testARunEndsWhenTheStrapGoesOnRefusingTheKey() async {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1000
        rig.connect(inBackground: true)
        rig.pass(120)
        let link = HeldLink(session)
        let left = rig.strap.loginsToRefuse, start = rig.now

        let run = await service(link, pause: { [unowned self] in self.rig.pass(0.25) }).run(kind: .appRefresh, timeout: 30)
        XCTAssertEqual(run.ending, .keyRejected)
        XCTAssertFalse(run.success)
        XCTAssertTrue(run.detail.contains("still trying"), run.detail)
        XCTAssertEqual(rig.strap.loginsToRefuse, left - 1)
        XCTAssertLessThan(rig.now.timeIntervalSince(start), 1)
        XCTAssertEqual(link.touches, [], "the session goes on trying, on this link")
        XCTAssertFalse(session.backgroundRunOwnsSyncs, "and what it syncs then is its own")

        rig.strap.loginsToRefuse = 0
        XCTAssertTrue(rig.pass(atMost: HelioSession.longestLoginPause + 1) { self.session.phase == .ready })
    }

    func testARunEndsWhenTheStrapAnswersNoLogin() async {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.losesReply = { endpoint, _ in endpoint == ZeppEndpoint.authentication }
        rig.connect(inBackground: true)
        rig.pass(60)
        let link = HeldLink(session)
        let start = rig.now
        let run = await service(link, pause: { [unowned self] in self.rig.pass(0.25) }).run(kind: .processing, timeout: 120)
        XCTAssertEqual(run.ending, .strapBusy)
        XCTAssertTrue(run.detail.contains("still trying"), run.detail)
        XCTAssertLessThan(rig.now.timeIntervalSince(start), HelioSession.authTimeout + 3)
        XCTAssertEqual(link.touches, [])
        XCTAssertNil(link.endedBusyAt)
    }

    func testARunLogsInAtOnceAndSyncs() async {
        rig.keys.acceptedBy = StrapNightRig.strapID
        rig.strap.loginsToRefuse = 1000
        rig.connect(inBackground: true)
        rig.pass(120)
        rig.strap.loginsToRefuse = 0
        let run = await service(HeldLink(session), pause: { [unowned self] in self.rig.pass(0.25) })
            .run(kind: .appRefresh, timeout: 30)
        XCTAssertEqual(run.ending, .synced)
    }

    // MARK: "Reset sync state"

    func testTheResetWaitsForTheMorning() {
        var isNight = true
        var latch = 0
        let reset = SyncStateReset(defaults: rig.defaults, syncRunning: { false }, workoutRunning: { false },
                                   smartAlarmRunning: { isNight }, clearStrapBusyLatch: { latch += 1 })
        XCTAssertEqual(reset.run(), .blocked(.smartAlarm))
        XCTAssertEqual(latch, 0)
        XCTAssertFalse(TroubleshootingSection.message(for: .blocked(.smartAlarm)).isEmpty)
        isNight = false
        XCTAssertEqual(reset.run(), .done)
        XCTAssertEqual(latch, 1)
    }
}

// MARK: - What the connection tells the alarm

@MainActor
final class HelioConnectionSmartAlarmTests: XCTestCase {

    private final class Listener: SmartAlarmStrapListener {
        var heard: [String] = []
        private(set) weak var strap: (any SmartAlarmStrap)?
        func strapIsReady(_ strap: any SmartAlarmStrap) {
            heard.append("ready")
            self.strap = strap
        }
        func strapIsGone() { heard.append("gone") }
        func strapSaidAwake() { heard.append("awake") }
        func strapSpoke() { heard.append("spoke") }
    }

    private var rig: StrapNightRig!
    private var connection: HelioConnection!
    private var listener: Listener!
    private var session: HelioSession { rig.session }
    /// What the app itself uses, put back afterwards.
    private var ownListener: (any SmartAlarmStrapListener)?
    private var ownWakes: (@MainActor (HelioWake) -> Void)!

    override func setUp() async throws {
        rig = StrapNightRig("connection")
        let listener = Listener()
        self.listener = listener
        ownListener = HelioConnection.smartAlarmListener
        ownWakes = HelioConnection.wakeHandler
        HelioConnection.smartAlarmListener = nil
        HelioConnection.wakeHandler = { [weak listener] wake in
            guard wake == .strapEvent else { return }
            listener?.heard.append("wake")
        }
        connection = HelioConnection(keyStore: rig.keys, breadcrumbs: HelioBreadcrumbs(
            observability: ObservabilityStore(rig.defaults), defaults: rig.defaults))
    }

    override func tearDown() async throws {
        rig.close()
        rig = nil
        connection = nil
        listener = nil
        HelioConnection.wakeHandler = ownWakes
        HelioConnection.smartAlarmListener = ownListener
    }

    func testTheAlarmHearsWhenTheStrapIsReadyAndWhenItIsGone() {
        HelioConnection.smartAlarmListener = listener
        rig.connect(settle: false)
        connection.installSessionForTesting(session)
        XCTAssertEqual(listener.heard, [], "not before its setup is done")
        rig.transport.drain()
        XCTAssertEqual(listener.heard, ["ready"])
        XCTAssertTrue(listener.strap === session)
        rig.pass(5)
        XCTAssertEqual(listener.heard, ["ready"])

        connection.centralStateChanged(.poweredOff)
        XCTAssertNil(connection.session)
        XCTAssertEqual(listener.heard, ["ready", "gone"])
    }

    /// iOS's Bluetooth service starts over in the middle of a night. Nobody reports that the link is dead.
    func testABluetoothResetEndsTheLinkAndTheNextPowerOnConnectsAgain() {
        HelioConnection.smartAlarmListener = listener
        rig.connect(settle: false)
        connection.installSessionForTesting(session)
        rig.transport.drain()
        session.startNightHeartRate()
        connection.centralStateChanged(.resetting)
        XCTAssertNil(connection.session)
        XCTAssertFalse(session.isLinkConnected)
        XCTAssertEqual(listener.heard, ["ready", "gone"])
        XCTAssertTrue(connection.reconnectArmedForPowerOn)
    }

    func testAStrapThatWasNeverReadyLeavesWithoutAWord() {
        HelioConnection.smartAlarmListener = listener
        rig.connect(settle: false)
        connection.installSessionForTesting(session)
        connection.centralStateChanged(.poweredOff)
        XCTAssertEqual(listener.heard, [])
    }

    func testAListenerThatComesLateIsToldAtOnce() {
        rig.connect()
        connection.installSessionForTesting(session)
        HelioConnection.smartAlarmListener = listener
        XCTAssertEqual(listener.heard, ["ready"])
        XCTAssertTrue(listener.strap === session)
        connection.disconnect()
        XCTAssertEqual(listener.heard, ["ready", "gone"])
    }

    /// "Disconnect" with a call and the night's stream going: both stop while the link is still there.
    func testDisconnectingStopsTheCallAndTheStreamFirst() {
        rig.connect()
        connection.installSessionForTesting(session)
        session.startNightHeartRate()
        var result: StrapCallResult?
        session.startCall(SmartWakePattern.steady.call, done: { result = $0 })
        rig.pass(1)
        XCTAssertTrue(rig.strap.isBuzzing)
        connection.disconnect()
        XCTAssertEqual(result?.end, .stopped)
        XCTAssertFalse(rig.strap.isBuzzing)
        XCTAssertFalse(rig.strap.isStreaming)
        XCTAssertNil(connection.session)
    }

    /// A hint, and it may come late: the alarm hears it, and hears it before a sync could take the strap.
    func testTheWokeUpHintReachesTheAlarmFirst() {
        HelioConnection.smartAlarmListener = listener
        rig.connect()
        connection.installSessionForTesting(session)
        connection.handle(.wokeUp)
        XCTAssertEqual(listener.heard, ["awake", "wake"])
    }

    func testWhateverArrivesIsAChanceToStartTheNightAtMostOnceAMinute() {
        HelioConnection.smartAlarmListener = listener
        rig.connect()
        connection.installSessionForTesting(session)
        connection.handle(.strapMessage(endpoint: ZeppEndpoint.connection, opcode: [0x03], length: 1))
        connection.handle(.strapNotification(.batteryLevel))
        connection.handle(.otherAppLoggedIn)
        XCTAssertEqual(listener.heard, ["spoke"])
        XCTAssertTrue(ObservabilityStore(rig.defaults).metricRecords().contains { $0.detail.contains("another app logged in") })
    }

    func testDuringTheNightsStreamNothingThatArrivesIsNews() {
        HelioConnection.smartAlarmListener = listener
        rig.connect()
        connection.installSessionForTesting(session)
        session.startNightHeartRate()
        connection.handle(.otherAppLoggedIn)
        XCTAssertEqual(listener.heard, [])
        session.stopNightHeartRate()
        connection.handle(.otherAppLoggedIn)
        XCTAssertEqual(listener.heard, ["spoke"])
    }

    func testTheMinuteBetweenTwoPiecesOfNews() {
        var news = StrapAlarmNews()
        let now = StrapNightRig.bedtime
        XCTAssertTrue(news.mayTellItSpoke(now: now))
        XCTAssertFalse(news.mayTellItSpoke(now: now.addingTimeInterval(59)))
        XCTAssertTrue(news.mayTellItSpoke(now: now.addingTimeInterval(60)))
        XCTAssertTrue(news.mayTellItSpoke(now: now), "a clock that was set back silences nothing")
    }

    func testANewTimeZoneReachesTheStrap() async throws {
        rig.connect()
        connection.installSessionForTesting(session)
        let changes: [Notification.Name] = [.NSSystemTimeZoneDidChange, UIApplication.significantTimeChangeNotification]
        for (index, change) in changes.enumerated() {
            NotificationCenter.default.post(name: change, object: nil)
            for _ in 0..<100 where rig.strap.timeSetCount < index + 2 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(rig.strap.timeSetCount, index + 2, "\(change.rawValue)")
        }
    }

    // MARK: A strap that Zepp holds

    /// It may not advertise at all, but iOS lists it.
    func testAStrapThatAnotherAppHoldsIsFoundAmongTheConnectedDevices() {
        let first = UUID(), second = UUID(), headphones = UUID(), nameless = UUID()
        var search = HelioStrapSearch()
        XCTAssertEqual(HelioStrapSearch.services, [ZeppGATT.mainServiceUUID, ZeppGATT.heartRateServiceUUID])
        XCTAssertNil(search.heldStrap(among: []))
        XCTAssertNil(search.heldStrap(among: [(id: headphones, name: "Headphones"), (id: nameless, name: nil)]))
        for name in ["Amazfit Helio Strap", "Amazfit Helio Strap 1A2B", "Amazfit Helio Strap-1A2B"] {
            XCTAssertEqual(search.heldStrap(among: [(id: headphones, name: "Headphones"), (id: first, name: name)]), first, name)
        }
        let straps: [(id: UUID, name: String?)] = [(id: first, name: "Amazfit Helio Strap"), (id: second, name: "Amazfit Helio Strap")]
        search.refusedBy(first)
        XCTAssertEqual(search.heldStrap(among: straps), second, "the first one refused the key")
        search.refusedBy(second)
        XCTAssertNil(search.heldStrap(among: straps))
    }
}

// MARK: - What is remembered about the key

@MainActor
final class HelioKeyMemoryTests: XCTestCase {
    private let suite = "test.HelioKeyMemoryTests"
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// The store of a new launch.
    private func makeStore() -> HelioKeyStore {
        HelioKeyStore(service: "com.standardsoftwaresolutions.opencircuit.tests.helio", account: "memory", defaults: defaults)
    }

    /// An earlier version stored a rejection after one refusal, which Zepp's login alone could cause.
    func testAnOldRejectionIsForgottenOnce() {
        defaults.set(true, forKey: HelioKeyStore.rejectedKey)
        let store = makeStore()
        XCTAssertFalse(store.isRejected)
        store.markRejected()
        XCTAssertTrue(makeStore().isRejected, "one that this version stores stays")
    }

    func testAStrapThatHasSyncedHadAcceptedTheKey() {
        HelioWakeState(defaults).lastCompletedSync = StrapNightRig.bedtime
        defaults.set(StrapNightRig.strapID, forKey: HelioConnection.savedPeripheralKey)
        let store = makeStore()
        XCTAssertTrue(store.wasAccepted(by: StrapNightRig.strapID))
        XCTAssertFalse(store.wasAccepted(by: "another strap"))
        XCTAssertTrue(store.wasEverAccepted)
    }

    func testAStrapThatNeverSyncedProvesNothing() {
        defaults.set(StrapNightRig.strapID, forKey: HelioConnection.savedPeripheralKey)
        XCTAssertFalse(makeStore().wasEverAccepted)
    }

    func testAnotherKeyStartsWithoutAPast() throws {
        let store = makeStore()
        store.noteAccepted(by: StrapNightRig.strapID)
        XCTAssertTrue(makeStore().wasAccepted(by: StrapNightRig.strapID), "also after a new launch")
        store.forget()
        XCTAssertFalse(store.wasEverAccepted)

        store.noteAccepted(by: StrapNightRig.strapID)
        do {
            _ = try store.save(pasted: StrapNightRig.keyHex)
        } catch HelioKeyStoreError.keychain(let status) where status == -34018 {
            throw XCTSkip("Keychain unavailable in an unsigned test host (errSecMissingEntitlement)")
        }
        XCTAssertFalse(store.wasEverAccepted)
        store.forget()
    }
}
