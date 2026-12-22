import Foundation
import OpenCircuitKit
import ZeppKit
@testable import OpenCircuit

/// `HelioSession` on the simulated strap for the smart wake alarm's tests: the Zepp app shares the link
/// (`SharedStrapLink`), one clock is moved by hand for everybody, and iOS suspends the app when it would.
/// Every key, time and reading is synthetic.
@MainActor
final class StrapNightRig {
    static let keyHex = "00112233445566778899aabbccddeeff"
    static let strapID = "5B1E4C2A-0000-4000-8000-0000000000B7"
    /// 2026-09-20T22:00:00Z. In the past, as every test clock here.
    static let bedtime = Date(timeIntervalSince1970: 1_789_862_400 + 22 * 3600)

    let strap: FakeZeppDevice
    let link: SharedStrapLink
    let keys = Keys()
    /// Outlives a connection, as `HelioConnection`'s does, but not the process.
    private(set) var findState: HelioFindState
    let defaults: UserDefaults
    let extraTime = ExtraTime()
    private(set) var session: HelioSession!
    private(set) var transport: Transport!

    var now = StrapNightRig.bedtime
    var zone = TimeZone(identifier: "UTC")!
    /// Before another login after one that failed.
    var loginPause: TimeInterval = 2
    var workoutHoldsLink = false
    /// Runs after the app has sent something and before it hears the answer.
    var inTheAir: () -> Void = {}
    private(set) var events: [HelioSessionEvent] = []
    private(set) var syncs: [HelioSyncResult] = []
    /// What the night's observer was told.
    private(set) var readings: [Int] = []

    var hold: SmartAlarmLinkHold { SmartAlarmLinkHold(defaults) }
    var nightStop: StrapNightStop { StrapNightStop(defaults) }

    private let suite: String
    private var lastArrival = Date.distantPast

    init(_ name: String) {
        suite = "test.StrapNightRig.\(name)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        strap = FakeZeppDevice(authKey: ZeppHex.bytes(Self.keyHex)!, privateKey: Array(UInt8(0x81)...UInt8(0x98)),
                               random: Array(UInt8(0xf0)...UInt8(0xff)), writeLength: 244)
        strap.services = [
            (0x0000, 0), (0x000A, 1), (0x000F, 0), (0x0015, 0), (0x001A, 1), (0x001D, 0), (0x0029, 0), (0x0043, 0),
            (0x0047, 0), (0x004B, 0), (0x0082, 0),
        ]
        // Made-up versions (§5.3), so setup doesn't wait for them.
        strap.deviceInfoReply = [0x02, 0x01, 0x0c, 0, 0, 0, 0, 0, 0, 0] + Array("9.9.9.9".utf8) + [0] + Array("1.2.3.4".utf8) + [0]
        strap.dataPacketLength = 200
        strap.streamsHeartRate = true
        link = SharedStrapLink(strap: strap, zepp: FakeZeppApp(authKey: HelioKeyText.parse(Self.keyHex)!))
        findState = HelioFindState(defaults: defaults)
        extraTime.clock = { [unowned self] in self.now }
        _ = strap.advance(to: now)
    }

    /// Call from `tearDown`.
    func close() {
        session?.linkLost()
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Connections

    /// A new connection: a new session, through its setup.
    @discardableResult
    func connect(inBackground: Bool = false, autoSync: Bool = false, settle: Bool = true) -> HelioSession {
        let transport = Transport(link)
        let session = HelioSession(
            transport: transport, identityID: Self.strapID, key: keys.load(), keyStore: keys, sink: Sink(),
            findState: findState,
            onSyncFinished: { [weak self] result, _ in self?.syncs.append(result) },
            onEvent: { [weak self] event in self?.events.append(event) },
            clock: { [unowned self] in self.now }, autoTick: false, autoSyncOnConnect: autoSync,
            workoutHoldsLink: { [unowned self] in self.workoutHoldsLink })
        session.appInBackground = inBackground
        session.extraTime = StrapExtraTime(extraTime.source)
        session.smartWakeEnvironment = StrapSmartWakeEnvironment(
            hold: hold, nightStop: nightStop, timeZone: { [unowned self] in self.zone },
            loginPause: { [unowned self] in self.loginPause })
        session.nightHeartRateObserver = { [weak self] bpm, _ in self?.readings.append(bpm) }
        // What other tests may have left in the standard defaults is none of this strap's business.
        session.orphanStop = StrapWorkoutOrphanStop(defaults)
        session.stepStreamFlag = StrapStepStreamFlag(defaults)
        session.workoutModeMarker = StrapWorkoutModeMarkerStore(defaults)
        self.transport?.isUp = false
        self.transport = transport
        self.session = session
        transport.session = session
        lastArrival = now
        session.start()
        if settle { transport.drain() }
        return session
    }

    /// A new connection whose first login Zepp spoils: it logs in between this app's question and the strap's answer,
    /// and the strap's yes to Zepp looks like one to this app.
    func connectWhileZeppLogsIn() {
        let asked = loginMessages
        connect(settle: false)
        for _ in 0..<50 where loginMessages == asked { transport.drain(1) }
        link.zeppLogsIn()
        transport.drain()
    }

    private var loginMessages: Int { strap.receivedEndpoints.filter { $0 == ZeppEndpoint.authentication }.count }

    /// The link drops: nothing goes out any more, and the session hears it.
    func drop() {
        transport.isUp = false
        session.linkLost()
    }

    /// iOS ends the process without a word to anyone. What is left is what was written down.
    func endProcess() {
        transport.isUp = false
        findState = HelioFindState(defaults: defaults)
    }

    /// The night holds the strap: the window begins and the strap's own alarm goes off that long after now.
    func takeHold(window: TimeInterval, deadline: TimeInterval) {
        hold.take(.init(until: now.addingTimeInterval(deadline + 300), windowStart: now.addingTimeInterval(window),
                        deadline: now.addingTimeInterval(deadline)))
    }

    /// Zepp logs in, and this app hears nothing of it (its replies came while iOS had suspended it, say).
    func zeppLogsInUnheard() {
        transport.isDeaf = true
        link.zeppLogsIn()
        transport.isDeaf = false
    }

    // MARK: Time

    /// Time passes a quarter of a second at a time, with the app running.
    func pass(_ seconds: TimeInterval, _ each: () -> Void = {}) {
        let end = now.addingTimeInterval(seconds)
        while now < end {
            now = min(end, now.addingTimeInterval(0.25))
            extraTime.takeBack(at: now)
            link.deliver(strap.advance(to: now))
            transport.drain()
            session.tick(now: now)
            inTheAir()
            transport.drain()
            each()
        }
        lastArrival = now   // the app was running until now
    }

    /// Until `condition` holds; false when it doesn't within `seconds`.
    @discardableResult
    func pass(atMost seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let end = now.addingTimeInterval(seconds)
        while now < end, !condition() { pass(0.25) }
        return condition()
    }

    /// The app off the screen with nothing else keeping it awake: iOS runs it for 10 s after something arrived, and
    /// while it holds extra time. Returns the seconds it was suspended.
    @discardableResult
    func sleep(_ seconds: Int, _ each: () -> Void = {}) -> Int {
        var suspended = 0
        for _ in 0..<seconds {
            now = now.addingTimeInterval(1)
            extraTime.takeBack(at: now)
            link.deliver(strap.advance(to: now))
            if transport.drain() { lastArrival = now }
            if now.timeIntervalSince(lastArrival) < 10 || extraTime.isHeld {
                session.tick(now: now)
                if transport.drain() { lastArrival = now }
            } else {
                suspended += 1
            }
            each()
        }
        return suspended
    }

    /// Something that waits for the strap, started and on its way.
    func begin<Value: Sendable>(_ work: @escaping @MainActor (HelioSession) async -> Value) async -> Task<Value, Never> {
        let current = session!
        let task = Task { @MainActor in await work(current) }
        await settle()
        return task
    }

    /// Lets everything that is waiting for the main actor run.
    func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    // MARK: What the strap got

    func count(_ command: [UInt8]) -> Int { strap.heartRateCommands.filter { $0 == command }.count }
    var starts: Int { count(ZeppHeartRateControl.start) }
    var stops: Int { count(ZeppHeartRateControl.stop) }
    var batteryRequests: Int { strap.receivedEndpoints.filter { $0 == ZeppEndpoint.battery }.count }
    /// Messages on the motor's endpoint, as the strap understood them: `01`, `03`, `06`.
    var motor: [UInt8] { strap.findOpcodes }

    // MARK: Stand-ins

    /// The radio. Everything that arrives waits for `drain()`, as CoreBluetooth hands it over a turn later.
    @MainActor
    final class Transport: HelioTransport {
        let maxWriteLength = 244
        var available = Set(ZeppCharacteristic.allCases).subtracting([.firmwareRevision, .currentTime])
        weak var session: HelioSession?
        /// The link is there. Without it nothing goes out or comes in.
        var isUp = true
        /// Notifications pass this app by.
        var isDeaf = false
        /// The strap's history doesn't get through.
        var holdsHistoryBack = false
        /// iOS hands `2A37` only to an app that subscribed to it.
        private(set) var hearsHeartRate = false
        private(set) var heartRateEnables = 0

        private let link: SharedStrapLink
        private var inbox: [(characteristic: ZeppCharacteristic, bytes: [UInt8]?, enabled: Bool)] = []

        init(_ link: SharedStrapLink) {
            self.link = link
            link.toApp = { [weak self] notification in self?.arrived(notification) }
        }

        private func arrived(_ notification: FakeZeppDevice.Notification) {
            guard isUp, !isDeaf, notification.characteristic != .heartRateMeasurement || hearsHeartRate else { return }
            inbox.append((notification.characteristic, notification.bytes, false))
        }

        func has(_ characteristic: ZeppCharacteristic) -> Bool { available.contains(characteristic) }
        func canNotify(_ characteristic: ZeppCharacteristic) -> Bool {
            has(characteristic) && ![ZeppCharacteristic.hardwareRevision, .firmwareRevision, .currentTime].contains(characteristic)
        }

        func write(_ write: ZeppWrite) {
            guard isUp else { return }
            link.appWrote(write)
        }

        func setNotify(_ characteristic: ZeppCharacteristic, enabled: Bool) {
            if characteristic == .heartRateMeasurement {
                hearsHeartRate = enabled
                if enabled { heartRateEnables += 1 }
            }
            inbox.append((characteristic, nil, enabled))
        }

        func read(_ characteristic: ZeppCharacteristic) {
            if characteristic == .batteryLevel { inbox.append((characteristic, [64], false)) }
        }

        /// Hands over what has arrived, or the first `most` of it. true when the strap sent something: iOS would have
        /// woken the app.
        @discardableResult
        func drain(_ most: Int = 100_000) -> Bool {
            var isWoken = false
            var kept: [(characteristic: ZeppCharacteristic, bytes: [UInt8]?, enabled: Bool)] = []
            var turns = 0
            while !inbox.isEmpty, turns < most {
                turns += 1
                let next = inbox.removeFirst()
                guard let bytes = next.bytes else {
                    session?.notificationStateChanged(next.characteristic, enabled: next.enabled, failed: false)
                    continue
                }
                if holdsHistoryBack, next.characteristic == .activityControl || next.characteristic == .activityData {
                    kept.append(next)
                    continue
                }
                isWoken = true
                session?.received(next.characteristic, bytes)
            }
            inbox.insert(contentsOf: kept, at: 0)
            return isWoken
        }
    }

    /// iOS's extra time, counted. It takes it back after 30 s.
    @MainActor
    final class ExtraTime {
        static let lasts: TimeInterval = 30
        var clock: () -> Date = { .distantPast }
        private(set) var begun = 0
        private var running: [Int: (since: Date, expired: @MainActor () -> Void)] = [:]
        var isHeld: Bool { !running.isEmpty }

        var source: StrapExtraTime.Source {
            StrapExtraTime.Source(
                begin: { [unowned self] expired in
                    self.begun += 1
                    self.running[self.begun] = (self.clock(), expired)
                    return self.begun
                },
                end: { [unowned self] token in self.running[token] = nil })
        }

        func takeBack(at now: Date) {
            let over = running.values.filter { now.timeIntervalSince($0.since) >= Self.lasts }
            for time in over { time.expired() }
        }
    }

    @MainActor
    final class Keys: HelioKeyStoring {
        var isRejected = false
        /// The strap that accepted the key, as `HelioKeyStore` remembers it.
        var acceptedBy: String?
        func load() -> ZeppAuthKey? { HelioKeyText.parse(StrapNightRig.keyHex) }
        func save(pasted text: String) throws -> Bool { true }
        func forget() {}
        func markRejected() { isRejected = true }
        func wasAccepted(by id: String) -> Bool { acceptedBy == id }
        func noteAccepted(by id: String) { acceptedBy = id }
        var wasEverAccepted: Bool { acceptedBy != nil }
    }

    /// Takes everything and keeps nothing: what a sync stores has its own tests.
    @MainActor
    private final class Sink: HelioHistorySink {
        func fetchCursors(timeline: SyncDeviceID, now: Date) -> [ZeppFetchType: Date] { [:] }
        func notBefore(timeline: SyncDeviceID, now: Date) -> Date? { nil }
        func beginSync(timeline: SyncDeviceID, now: Date) {}
        func persist(_ round: ZeppFetchRound, timeline: SyncDeviceID, now: Date) -> Bool { true }
        func finishSync(timeline: SyncDeviceID, now: Date) -> HelioSyncResult { HelioSyncResult() }
    }
}
