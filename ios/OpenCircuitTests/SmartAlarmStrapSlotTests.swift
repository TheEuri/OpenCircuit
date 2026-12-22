import OpenCircuitKit
import XCTest
import ZeppKit
@testable import OpenCircuit

// The smart wake alarm's own slot on the strap: its rules alone, then `SmartAlarmStrapSlot` over the app's real
// `ZeppAlarmEditor` and a made-up strap. Nothing here waits: the test moves the one clock.

/// December 2026, where this person lives; the 21st is a Monday.
private let home: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
    return calendar
}()

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
    home.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
}

private let workdays: Set<Int> = [2, 3, 4, 5, 6]

private func wake(_ hour: Int, _ minute: Int, _ weekdays: Set<Int> = [], on: Bool = true) -> SmartWakeStrapAlarm {
    SmartWakeStrapAlarm(minuteOfDay: hour * 60 + minute, weekdays: weekdays, isEnabled: on)
}

// MARK: - The rules

final class SmartAlarmSlotPlannerTests: XCTestCase {
    private typealias Entry = SmartAlarmSlotRecord.Entry
    private typealias Owned = SmartAlarmSlotRecord.Owned
    private typealias Progress = SmartAlarmSlotRecord.Progress

    private func record(_ wanted: Entry?, _ progress: Progress = .due, owned: Owned? = nil) -> SmartAlarmSlotRecord {
        SmartAlarmSlotRecord(strapID: "strap", wish: SmartAlarmSlotRecord.Wish(entry: wanted, progress: progress), owned: owned)
    }

    func testTheStrapCountsItsDaysFromMonday() throws {
        // ZEPP_PROTOCOL.md, example F.
        XCTAssertEqual(try wake(6, 30, workdays).inSlot(0).record(), [0x04, 0x00, 0x06, 0x1e, 0x1f, 0, 0, 0, 0, 0])
        let bytes = (1...7).map { wake(7, 0, [$0]).inSlot(0).days.rawValue }
        XCTAssertEqual(bytes, [0x40, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20])
        for days in UInt8(0)..<0x80 {
            let alarm = ZeppAlarm(slot: 4, hour: 23, minute: 59, days: ZeppAlarmDays(rawValue: days), isEnabled: days % 2 == 0)
            XCTAssertEqual(SmartWakeStrapAlarm(alarm).inSlot(4), alarm)
        }
    }

    func testOneThatRingsOnceIsNoLongerWantedFromItsTimeOn() {
        var once = record(Entry(alarm: wake(7, 0), expires: date(22, 7)), .seen)
        once.wish.quietUntil = date(22, 7, 2)
        XCTAssertEqual(once.tidied(at: date(22, 6, 59, 59)), once)
        var over = record(nil)
        over.wish.quietUntil = date(22, 7, 2)
        XCTAssertEqual(once.tidied(at: date(22, 7)), over)

        let weekly = record(Entry(alarm: wake(7, 0, workdays)), .seen)
        XCTAssertEqual(weekly.tidied(at: date(31, 7)), weekly)
    }

    func testWhatAListMakesOfAWish() {
        let wanted = Entry(alarm: wake(7, 0, workdays))
        let owned = Owned(slot: 2, held: Entry(alarm: wake(6, 30, workdays)), sent: wanted)
        func progress(from progress: Progress, _ alarms: [ZeppAlarm]) -> Progress {
            SmartAlarmSlotPlanner.reading(alarms, of: record(wanted, progress, owned: owned), isClockSet: true,
                                          shortcutsSlot: nil, at: date(21, 22)).wish.progress
        }
        let new = [wake(7, 0, workdays).inSlot(2)]
        for each in [Progress.due, .noFreeSlot, .taken, .seen, .gone, .unconfirmed] {
            XCTAssertEqual(progress(from: each, new), .seen)
        }
        // Still the old one: written once more, over itself.
        let old = [wake(6, 30, workdays).inSlot(2)]
        XCTAssertEqual(progress(from: .due, old), .due)
        XCTAssertEqual(progress(from: .taken, old), .due)
        XCTAssertEqual(progress(from: .seen, old), .gone)
        // Nothing of ours.
        XCTAssertEqual(progress(from: .due, []), .due)
        XCTAssertEqual(progress(from: .taken, []), .unconfirmed)
        XCTAssertEqual(progress(from: .seen, []), .gone)
        XCTAssertEqual(progress(from: .gone, []), .gone)
        XCTAssertEqual(progress(from: .unconfirmed, []), .unconfirmed)
        // No room.
        let full = (0..<ZeppAlarm.slotCount).map { ZeppAlarm(slot: $0, hour: 5, minute: $0) }
        XCTAssertEqual(progress(from: .due, full), .noFreeSlot)
        XCTAssertEqual(progress(from: .noFreeSlot, full), .noFreeSlot)
        XCTAssertEqual(progress(from: .noFreeSlot, Array(full.dropLast())), .due)
    }

    func testTheSlotIsLeftAloneAroundItsTime() {
        func quietUntil(_ record: SmartAlarmSlotRecord, _ now: Date) -> Date? {
            SmartAlarmSlotPlanner.quietUntil(record, at: now, calendar: home)
        }
        // At 7:00 on the strap, to become 9:00.
        var change = record(Entry(alarm: wake(9, 0, workdays)), owned: Owned(slot: 0, held: Entry(alarm: wake(7, 0, workdays))))
        XCTAssertNil(quietUntil(change, date(22, 6, 59, 39)))
        XCTAssertEqual(quietUntil(change, date(22, 6, 59, 40)), date(22, 7, 1, 10))
        XCTAssertEqual(quietUntil(change, date(22, 7, 1, 9)), date(22, 7, 1, 10))
        XCTAssertNil(quietUntil(change, date(22, 7, 1, 10)))
        XCTAssertEqual(quietUntil(change, date(22, 9)), date(22, 9, 1, 10))
        XCTAssertNil(quietUntil(change, date(26, 7)), "it doesn't go off on a Saturday")
        // The caller's own wait, when it is the longer one.
        change.wish.quietUntil = date(22, 7, 2)
        XCTAssertEqual(quietUntil(change, date(22, 7)), date(22, 7, 2))
        XCTAssertNil(quietUntil(change, date(22, 7, 2)))

        let off = record(nil, owned: Owned(slot: 0, held: Entry(alarm: wake(7, 0, workdays, on: false))))
        XCTAssertNil(quietUntil(off, date(22, 7)))
        // One that rings once may be off already while it still vibrates.
        let rang = record(nil, owned: Owned(slot: 0, held: Entry(alarm: wake(7, 0, on: false), expires: date(22, 7))))
        XCTAssertEqual(quietUntil(rang, date(22, 7, 0, 5)), date(22, 7, 1, 10))
    }

    func testOnlyAFreeSlotOrOurOwnIsEverWritten() {
        var random = SeededGenerator(seed: 1)
        let some = [wake(6, 30, workdays), wake(7, 0, workdays), wake(7, 0), wake(7, 0, [3], on: false)]
        let progresses: [Progress] = [.due, .noFreeSlot, .taken, .seen, .gone, .unconfirmed]
        for _ in 0..<4000 {
            var alarms: [ZeppAlarm] = []
            let density = Int.random(in: 0...10, using: &random)
            for slot in 0..<ZeppAlarm.slotCount where Int.random(in: 0..<10, using: &random) < density {
                alarms.append(some.randomElement(using: &random)!.inSlot(slot))
            }
            var owned: Owned?
            if Bool.random(using: &random) {
                owned = Owned(slot: UInt8.random(in: 0..<ZeppAlarm.slotCount, using: &random),
                              held: Entry(alarm: some.randomElement(using: &random)!),
                              sent: Entry(alarm: some.randomElement(using: &random)!))
            }
            let wanted: Entry? = Bool.random(using: &random) ? Entry(alarm: some.randomElement(using: &random)!) : nil
            let before = record(wanted, progresses.randomElement(using: &random)!, owned: owned)
            let after = SmartAlarmSlotPlanner.reading(alarms, of: before, isClockSet: true, shortcutsSlot: nil, at: date(21, 22))
            let write = SmartAlarmSlotPlanner.write(for: after, on: alarms)
            XCTAssertEqual(write != nil, after.isDue, "what is due can be written")
            guard let write else { continue }
            let there = alarms.first { $0.slot == write.slot }
            if case .add = write {
                XCTAssertNil(there)
                XCTAssertEqual(alarms.filter { $0.slot < write.slot }.count, Int(write.slot), "the slot the editor takes, too")
            } else {
                let ours = [owned?.held, owned?.sent].compactMap { $0?.alarm.minuteOfDay }
                XCTAssertEqual(write.slot, owned?.slot)
                XCTAssertTrue(there.map { ours.contains(SmartWakeStrapAlarm($0).minuteOfDay) } ?? false)
            }
        }
    }
}

// MARK: - The strap

/// Ten slots, and how the strap answers. It outlives the connections to it.
@MainActor
private final class StrapMemory {
    let id: String
    /// The ten-byte records, by slot.
    private(set) var records: [UInt8: [UInt8]] = [:]
    /// Every command it got, oldest first.
    private(set) var commands: [[UInt8]] = []

    /// What it says to a write; nil: nothing.
    var ack: UInt8? = ZeppAlarmReply.successStatus
    var storesWrites = true
    var answersReads = true
    /// Its list names a slot that doesn't exist.
    var garbles = false
    /// It says that its alarms changed, also when it was us.
    var announces = false
    /// What it makes of a record it is told to store.
    var rewrite: ([UInt8]) -> [UInt8] = { $0 }

    init(id: String = "strap") { self.id = id }

    /// The commands that change something.
    var writes: [[UInt8]] { commands.filter { $0 != ZeppAlarmCommand.readAll } }

    var alarms: [UInt8: SmartWakeStrapAlarm] {
        records.compactMapValues { record in ZeppAlarm.parse(record: record[...]).map { SmartWakeStrapAlarm($0) } }
    }

    func put(_ alarm: ZeppAlarm) { store(try! alarm.record()) }
    func remove(_ slot: UInt8) { records[slot] = nil }

    private func store(_ record: [UInt8]) {
        var stored = record
        stored[8] = 1
        records[record[1]] = stored
    }

    func answer(_ command: [UInt8]) -> [[UInt8]] {
        commands.append(command)
        if command == ZeppAlarmCommand.readAll { return answersReads ? [list] : [] }
        let isDelete = command[0] == 0x05
        if storesWrites {
            if isDelete { remove(command[2]) } else { store(rewrite(Array(command[2...]))) }
        }
        var answers: [[UInt8]] = []
        if let ack { answers.append([isDelete ? 0x06 : 0x04, ack]) }
        if announces, storesWrites { answers.append([0x0f]) }
        return answers
    }

    private var list: [UInt8] {
        if garbles { return [0x0a, 1, 0x04, 12, 7, 0, 0, 0, 0, 0, 1, 0] }
        var list: [UInt8] = [0x0a, UInt8(records.count)]
        for slot in records.keys.sorted() { list += records[slot] ?? [] }
        return list
    }
}

/// One connection, with the alarm editor driven the way `HelioSession` drives it. What the strap sends waits until the
/// test lets it through, as Bluetooth hands it over a moment later.
@MainActor
private final class StrapLink: SmartAlarmStrap {
    private let memory: StrapMemory
    private let clock: () -> Date
    private var editor: ZeppAlarmEditor
    private var inbox: [[UInt8]] = []
    private(set) var isLinkConnected = true
    /// The next list is the one setup reads.
    var isInSetup = false
    var smartAlarmEditorObserver: (@MainActor (ZeppAlarmEditor.Event) -> Void)?
    var onSmartAlarmSetupRead: (@MainActor () -> Void)?

    init(_ memory: StrapMemory, offersAlarms: Bool, clock: @escaping () -> Date) {
        self.memory = memory
        self.clock = clock
        let services = ZeppServicesList.parse([0x04, 0x01, 0x00, offersAlarms ? 0x0f : 0x10, 0x00, 0x00])
        let offered = ZeppControlCapabilities(model: .helioStrap, isAuthenticated: true, services: services)
        editor = ZeppAlarmEditor(capabilities: offered)
    }

    var identityID: String { memory.id }
    var alarmEditor: ZeppAlarmEditor? { editor }

    func readAlarms() { _ = send { try $0.read(now: self.clock()) } }

    func addAlarm(hour: UInt8, minute: UInt8, days: ZeppAlarmDays, quiet: Bool) -> String? {
        send { try $0.add(hour: hour, minute: minute, days: days, now: self.clock()) }
    }

    func replaceAlarm(_ alarm: ZeppAlarm, quiet: Bool) -> String? {
        send { try $0.replace(alarm, now: self.clock()) }
    }

    func deleteAlarm(slot: UInt8, quiet: Bool) -> String? {
        send { try $0.delete(slot: slot, now: self.clock()) }
    }

    func setClock() { editor.noteTimeSetReply([0x06, 0x01]) }
    func announceChange() { inbox.append([0x0f]) }

    func drop() {
        isLinkConnected = false
        inbox = []
    }

    /// Hands over the next thing the strap sent; false when there is nothing.
    func deliver() -> Bool {
        guard !inbox.isEmpty else { return false }
        let payload = inbox.removeFirst()
        handle(editor.receive(payload, now: clock()))
        return true
    }

    func tick() { handle(editor.tick(now: clock())) }

    /// nil: sent.
    private func send(_ step: (inout ZeppAlarmEditor) throws -> ZeppAlarmEditor.Output) -> String? {
        do {
            var next = editor
            let output = try step(&next)
            editor = next
            handle(output)
            return nil
        } catch {
            return "\(error)"
        }
    }

    private func handle(_ output: ZeppAlarmEditor.Output) {
        for message in output.messages { inbox += memory.answer(message.payload) }
        for event in output.events {
            if isInSetup, case .listRead = event {
                isInSetup = false
                onSmartAlarmSetupRead?()
            }
            if event == .changedOnStrap { readAlarms() }
            smartAlarmEditorObserver?(event)
        }
    }

    // MARK: What has nothing to do with alarms

    var ready: Bool { isLinkConnected }
    var batteryPercent: Int? { nil }
    var canStreamHeartRate: Bool { false }
    var nightHeartRateObserver: (@MainActor (Int, Date) -> Void)?
    func startNightHeartRate() -> Bool { false }
    func stopNightHeartRate() {}
    var nightStream: StrapNightStream { .off }
    var nightStreamReport: StrapNightStreamReport { StrapNightStreamReport() }
    func checkCallWorks() async -> Bool { false }
    func playCall(_ pulses: [SmartWakePulse], onFirstAnswer: @escaping @MainActor (Date) -> Void) async -> StrapCallResult {
        StrapCallResult()
    }
    func stopCall() {}
}

// MARK: - The slot

@MainActor
final class SmartAlarmStrapSlotTests: XCTestCase {
    private let suite = "test.SmartAlarmStrapSlotTests"
    private let main = SmartAlarmStrapSlot.main
    private let rehearsal = SmartAlarmStrapSlot.rehearsal
    private var defaults: UserDefaults!
    private var now = Date.distantPast
    private var strap: StrapMemory!
    private var link: StrapLink?
    private var slots: [SmartAlarmStrapSlot] = []
    /// What a slot said each time it called.
    private var said: [SmartAlarmStrapSlot.State] = []

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        startOver()
    }

    override func tearDown() {
        slots = []
        link = nil
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// Monday, 22:00, with an empty strap.
    private func startOver() {
        defaults.removePersistentDomain(forName: suite)
        slots = []
        link = nil
        strap = StrapMemory()
        now = date(21, 22)
    }

    private func listen(to slot: SmartAlarmStrapSlot) {
        said = []
        slot.onChange = { [unowned self, unowned slot] in self.said.append(slot.state) }
    }

    private func makeSlot(_ name: String = SmartAlarmStrapSlot.main) -> SmartAlarmStrapSlot {
        let slot = SmartAlarmStrapSlot(name: name, defaults: defaults, clock: { [unowned self] in self.now }, calendar: { home })
        slots.append(slot)
        return slot
    }

    /// The app ended, and iOS started it again.
    private func relaunch() -> SmartAlarmStrapSlot {
        slots = []
        link = nil
        return makeSlot()
    }

    /// A connection that finished its setup, wired the way the alarm's controller does it.
    private func connect(offersAlarms: Bool = true, setsClock: Bool = true) {
        let link = StrapLink(strap, offersAlarms: offersAlarms, clock: { [unowned self] in self.now })
        if setsClock { link.setClock() }
        link.smartAlarmEditorObserver = { [unowned self] event in self.slots.forEach { $0.editorSaid(event) } }
        link.onSmartAlarmSetupRead = { [unowned self] in self.slots.forEach { $0.setupRead() } }
        self.link = link
        slots.forEach { $0.attach(to: link) }
        settle()
    }

    private func drop() {
        link?.drop()
        slots.forEach { $0.detach() }
    }

    /// The next thing the strap sent.
    private func deliver(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(link?.deliver(), true, "the strap has nothing to say", file: file, line: line)
    }

    /// Everything on its way arrives.
    private func settle(file: StaticString = #filePath, line: UInt = #line) {
        var count = 0
        while link?.deliver() == true {
            count += 1
            if count > 200 { return XCTFail("the app and the strap never stop talking", file: file, line: line) }
        }
    }

    /// Time goes by with the app running. Only a slot that says it has work gets ticks.
    private func pass(_ seconds: Int) {
        for _ in 0..<seconds {
            now += 1
            link?.tick()
            for slot in slots where slot.isWorking { slot.tick(at: now) }
            settle()
        }
    }

    /// A slot that has `alarm` on a connected strap.
    private func saved(_ alarm: SmartWakeStrapAlarm, expires: Date? = nil,
                       file: StaticString = #filePath, line: UInt = #line) -> SmartAlarmStrapSlot {
        let slot = makeSlot()
        connect()
        slot.want(alarm, quietUntil: nil, expires: expires)
        settle()
        assertSaved(slot, alarm, file: file, line: line)
        return slot
    }

    /// The strap's own list had it just now.
    private func assertSaved(_ slot: SmartAlarmStrapSlot, _ alarm: SmartWakeStrapAlarm,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(slot.state, .saved(checkedAt: now), file: file, line: line)
        XCTAssertEqual(slot.held, alarm, file: file, line: line)
        XCTAssertFalse(slot.isWorking, file: file, line: line)
        XCTAssertTrue(strap.alarms.values.contains(alarm), file: file, line: line)
    }

    // MARK: Storing it

    func testItTakesASlotOfItsOwnAndIsSavedOnlyOnceTheStrapListsIt() {
        // The very same alarm, made in Zepp. It is theirs to delete, so ours doesn't lean on it.
        strap.put(ZeppAlarm(slot: 0, hour: 7, minute: 0, days: .weekdays))
        let slot = makeSlot()
        connect()
        XCTAssertEqual(slot.state, .none)
        XCTAssertEqual(strap.commands, [], "nothing wanted, nothing asked")

        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        XCTAssertEqual(strap.commands, [[0x09]], "its list first")
        XCTAssertEqual(slot.state, .saving)
        XCTAssertTrue(slot.isWorking)
        deliver()
        XCTAssertEqual(strap.writes, [[0x03, 0x01, 0x04, 1, 7, 0, 0x1f, 0, 0, 0, 0, 0]])
        deliver()   // it took it
        XCTAssertEqual(slot.state, .saving)
        XCTAssertNil(slot.held)
        deliver()   // its list
        assertSaved(slot, wake(7, 0, workdays))
        settle()
        XCTAssertEqual(strap.writes.count, 1)
    }

    func testTheSameWishCostsNothing() {
        let slot = saved(wake(7, 0, workdays))
        let commands = strap.commands
        listen(to: slot)
        for _ in 0..<4 {
            pass(30)
            slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        }
        XCTAssertEqual(strap.commands, commands)
        XCTAssertEqual(said, [])
    }

    func testANewTimeTakesTheOldOnesPlace() {
        let slot = saved(wake(7, 0, workdays))
        slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
        XCTAssertEqual(slot.state, .saving)
        XCTAssertEqual(slot.held, wake(7, 0, workdays), "until the strap has the new one, this one goes off")
        settle()
        assertSaved(slot, wake(7, 30, workdays))
        XCTAssertEqual(strap.alarms, [0: wake(7, 30, workdays)])
    }

    func testASkippedMorningGoesOutAndComesBack() {
        let slot = saved(wake(7, 0, workdays))
        for days in [workdays.subtracting([3]), workdays] {
            slot.want(wake(7, 0, days), quietUntil: nil, expires: nil)
            settle()
            assertSaved(slot, wake(7, 0, days))
            XCTAssertEqual(strap.records.count, 1)
        }
    }

    func testTheOnlyMorningSkippedSwitchesItOff() {
        let slot = saved(wake(7, 0, [3]))
        slot.want(wake(7, 0, [3], on: false), quietUntil: nil, expires: nil)
        settle()
        assertSaved(slot, wake(7, 0, [3], on: false))
        XCTAssertEqual(strap.records, [0: [0x00, 0, 7, 0, 0x02, 0, 0, 0, 1, 0]], "its day stays")
    }

    func testAnAlarmThatIsOffNeedsNoSlot() {
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, [3], on: false), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .saved(checkedAt: now))
        XCTAssertNil(slot.held)
        XCTAssertEqual(strap.writes, [])
    }

    func testOfTwoQuickWishesTheLastOneStays() {
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0), quietUntil: nil, expires: nil)
        slot.want(wake(7, 15), quietUntil: nil, expires: nil)
        settle()
        assertSaved(slot, wake(7, 15))
        XCTAssertEqual(strap.writes.count, 1, "the first one never went out")

        slot.want(wake(7, 30), quietUntil: nil, expires: nil)
        deliver()   // the list, and the write goes out
        slot.want(wake(7, 45), quietUntil: nil, expires: nil)
        settle()
        assertSaved(slot, wake(7, 45))
        XCTAssertEqual(strap.alarms, [0: wake(7, 45)])
    }

    func testTurnedOffItLeavesTheStrap() {
        strap.put(ZeppAlarm(slot: 0, hour: 9, minute: 15, days: .weekend))
        let slot = saved(wake(7, 0, workdays))
        slot.want(nil, quietUntil: nil, expires: nil)
        XCTAssertEqual(slot.state, .saving)
        settle()
        XCTAssertEqual(slot.state, .none)
        XCTAssertNil(slot.held)
        XCTAssertEqual(strap.writes.last, [0x05, 0x01, 1])
        XCTAssertEqual(strap.alarms, [0: wake(9, 15, [1, 7])])

        let commands = strap.commands
        slot.check()
        pass(60)
        XCTAssertEqual(strap.commands, commands, "with nothing of ours there, the strap is left alone")
    }

    func testAStrapThatAnnouncesOurOwnChangesIsReadOnceMore() {
        strap.announces = true
        let slot = saved(wake(7, 0, workdays))
        XCTAssertEqual(strap.commands.map { $0[0] }, [0x09, 0x03, 0x09, 0x09])
        slot.want(nil, quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .none)
        XCTAssertEqual(strap.records, [:])
    }

    // MARK: When the strap doesn't confirm

    func testWithoutAnAnswerItsListDecides() {
        strap.ack = nil
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .saving)
        pass(5)
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1)

        strap.storesWrites = false
        slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
        pass(120)
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(slot.held, wake(7, 0, workdays), "what its list still has")
        XCTAssertFalse(slot.isWorking)
        XCTAssertEqual(strap.writes.count, 2, "a strap that says nothing isn't asked over and over")
        strap.ack = 1
        strap.storesWrites = true
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 30, workdays))
    }

    func testARefusedChangeGoesOutAgainAtTheNextConnection() {
        let slot = saved(wake(7, 0, workdays))
        strap.ack = 2
        strap.storesWrites = false
        slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .notConfirmed)
        drop()
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertEqual(slot.held, wake(7, 0, workdays))
        strap.ack = 1
        strap.storesWrites = true
        connect()
        assertSaved(slot, wake(7, 30, workdays))
        XCTAssertEqual(strap.records.count, 1)
    }

    func testAStrapThatMakesSomethingElseOfItGivesUpOnlyOneSlot() {
        strap.rewrite = { record in
            var everyDay = record
            everyDay[4] = 0x7f
            return everyDay
        }
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(slot.held, wake(7, 0, [1, 2, 3, 4, 5, 6, 7]), "what goes off is what its list says")
        for _ in 0..<3 {
            drop()
            connect()
        }
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(strap.records.count, 1)
        strap.rewrite = { $0 }
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.records.count, 1)
    }

    func testOneTheStrapTookButNeverListedIsNotAddedAgainByItself() {
        strap.storesWrites = false
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .notConfirmed)
        for _ in 0..<3 {
            drop()
            connect()
        }
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(strap.writes.count, 1, "one more at each connection could fill the ten slots")
        strap.storesWrites = true
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
    }

    func testAnotherAlarmChangedAlongIsNoSuccess() {
        strap.put(ZeppAlarm(slot: 0, hour: 9, minute: 15, days: .weekend))
        strap.rewrite = { [unowned self] record in
            self.strap.remove(0)
            return record
        }
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(slot.held, wake(7, 0, workdays), "ours is there all the same")
        slot.check()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1)
    }

    // MARK: Every later list

    func testEveryListCountsWhoeverAskedForIt() {
        let slot = saved(wake(7, 0, workdays))
        pass(600)
        link?.readAlarms()   // the Alarms screen
        settle()
        assertSaved(slot, wake(7, 0, workdays))
    }

    func testSetupHandsItsListRoundTwice() {
        let slot = makeSlot()
        connect()
        link?.isInSetup = true
        link?.readAlarms()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1, "its list came round again after the write went out, without our alarm")
    }

    func testOneThatIsGoneIsSaidAtOnceAndComesBackOnlyWhenAsked() {
        let slot = saved(wake(7, 0, workdays))
        listen(to: slot)
        strap.remove(0)
        link?.announceChange()
        settle()
        XCTAssertEqual(slot.state, .changedElsewhere)
        XCTAssertNil(slot.held)
        XCTAssertEqual(said, [.changedElsewhere], "said once, state and alarm together")

        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        drop()
        connect()
        XCTAssertEqual(slot.state, .changedElsewhere)
        XCTAssertEqual(strap.writes.count, 1)
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
    }

    func testSwitchedOffElsewhereItIsPutBackWhereItIs() {
        let slot = saved(wake(7, 0, workdays))
        strap.put(ZeppAlarm(slot: 0, hour: 7, minute: 0, days: .weekdays, isEnabled: false))
        link?.announceChange()
        settle()
        XCTAssertEqual(slot.state, .changedElsewhere)
        XCTAssertEqual(slot.held, wake(7, 0, workdays, on: false))
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.records.count, 1)
    }

    func testEditedElsewhereItIsTheirs() {
        let slot = saved(wake(7, 0, workdays))
        strap.put(ZeppAlarm(slot: 0, hour: 7, minute: 20, days: .weekdays))
        link?.announceChange()
        settle()
        XCTAssertEqual(slot.state, .changedElsewhere)
        XCTAssertNil(slot.held)
        XCTAssertEqual(SmartAlarmStrapSlot.ownedSlots(strapID: strap.id, defaults: defaults), [])
        slot.want(nil, quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .none)
        XCTAssertEqual(strap.alarms, [0: wake(7, 20, workdays)])
    }

    func testAListThatDoesNotComeIsSaidAfterThreeTries() {
        strap.answersReads = false
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        pass(24)
        XCTAssertEqual(slot.state, .saving)
        XCTAssertEqual(strap.commands.count, 2)
        pass(36)
        XCTAssertEqual(slot.state, .notConfirmed, "it does have alarms")
        XCTAssertFalse(slot.isWorking)
        pass(300)
        XCTAssertEqual(strap.commands.count, 3)

        slot.writeAgain()
        XCTAssertEqual(slot.state, .saving)
        XCTAssertEqual(strap.commands.count, 4, "asked at once")
        pass(60)
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(strap.commands.count, 6, "and three times again")
        strap.answersReads = true
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
    }

    func testAChangeForAStrapThatFellSilent() {
        let slot = saved(wake(7, 0, workdays))
        let then = now
        strap.answersReads = false
        slot.want(wake(6, 0, workdays), quietUntil: nil, expires: nil)
        pass(60)
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(slot.held, wake(7, 0, workdays), "it still goes off")
        XCTAssertEqual(strap.writes.count, 1)
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        pass(60)
        XCTAssertEqual(slot.state, .saved(checkedAt: then), "changed back: the strap has had it all along")
    }

    func testSaveAgainTakesOneTapWhenOnlyTheListWasMissing() {
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        strap.storesWrites = false
        strap.answersReads = false
        settle()   // it said yes to the alarm, and then no more
        pass(65)
        XCTAssertEqual(slot.state, .notConfirmed)
        XCTAssertEqual(strap.writes.count, 1)
        strap.storesWrites = true
        strap.answersReads = true
        slot.writeAgain()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 2)
    }

    func testAReadThatFailsLaterTakesNothingBack() {
        let slot = saved(wake(7, 0, workdays))
        let then = now
        strap.answersReads = false
        pass(60)
        slot.check()
        pass(120)
        XCTAssertEqual(slot.state, .saved(checkedAt: then))
        XCTAssertEqual(slot.held, wake(7, 0, workdays))
    }

    func testWithoutAUsableListNothingIsWritten() {
        strap.garbles = true
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        pass(60)
        XCTAssertEqual(slot.state, .unavailable)
        XCTAssertEqual(strap.commands, [[0x09]])
        drop()
        XCTAssertEqual(slot.state, .waitingForStrap)

        connect(offersAlarms: false)
        XCTAssertEqual(slot.state, .unavailable)
        XCTAssertFalse(slot.isWorking)
        XCTAssertEqual(strap.commands.count, 1)

        strap.garbles = false
        connect()
        assertSaved(slot, wake(7, 0, workdays))

        slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
        deliver()   // its list, and the change goes out
        strap.garbles = true
        settle()
        XCTAssertEqual(slot.state, .unavailable, "on this connection, saving again could do nothing")
        XCTAssertFalse(slot.isWorking)
    }

    func testWithoutTheStrapsClockNothingIsWrittenOrPromised() {
        let slot = makeSlot()
        connect(setsClock: false)
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertFalse(slot.isWorking)
        XCTAssertEqual(strap.writes, [])
        drop()
        connect()
        assertSaved(slot, wake(7, 0, workdays))

        // It is there, but nobody knows what time the strap thinks it is.
        drop()
        connect(setsClock: false)
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertNil(slot.held)
        link?.setClock()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1)
    }

    // MARK: Away, and back

    func testAWishMadeWhileTheStrapIsAwayOutlivesTheApp() {
        makeSlot().want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        var slot = relaunch()
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertFalse(slot.isWorking)
        connect()
        assertSaved(slot, wake(7, 0, workdays))

        let then = now
        now += 3600
        slot = relaunch()
        XCTAssertEqual(slot.state, .saved(checkedAt: then))
        XCTAssertEqual(slot.held, wake(7, 0, workdays))
        connect()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1)
    }

    func testALinkLostHalfwayLeavesNothingToRelyOn() {
        for isStored in [true, false] {
            startOver()
            let slot = saved(wake(7, 0, workdays))
            strap.storesWrites = isStored
            slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
            deliver()   // its list, and the change goes out
            drop()
            XCTAssertEqual(slot.state, .waitingForStrap)
            XCTAssertNil(slot.held, "it may have the old one, the new one or neither")
            strap.storesWrites = true
            connect()
            assertSaved(slot, wake(7, 30, workdays))
            XCTAssertEqual(strap.records.count, 1)
            XCTAssertEqual(strap.writes.count, isStored ? 2 : 3)
        }
    }

    func testANewOneLostHalfwayIsRecognisedLater() {
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        deliver()   // its list, and the alarm goes out
        drop()
        XCTAssertNil(slot.held)
        XCTAssertEqual(relaunch().state, .waitingForStrap)
        connect()
        assertSaved(slots[0], wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1)
    }

    func testALinkLostWhileItIsTakenOff() {
        for isStored in [true, false] {
            startOver()
            let slot = saved(wake(7, 0, workdays))
            strap.storesWrites = isStored
            slot.want(nil, quietUntil: nil, expires: nil)
            deliver()
            drop()
            XCTAssertEqual(slot.state, .waitingForStrap)
            XCTAssertNil(slot.held)
            strap.storesWrites = true
            connect()
            XCTAssertEqual(slot.state, .none)
            XCTAssertEqual(strap.records, [:])
        }
    }

    func testAChangeUndoneWhileTheStrapIsAway() {
        let slot = saved(wake(7, 0, workdays))
        let then = now
        drop()
        now += 60
        slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertEqual(slot.held, wake(7, 0, workdays))
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        XCTAssertEqual(slot.state, .saved(checkedAt: then))
        connect()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.writes.count, 1)
    }

    func testAnotherStrapStartsFromNothing() {
        let slot = saved(wake(7, 0, workdays))
        drop()
        strap = StrapMemory(id: "another")
        strap.put(ZeppAlarm(slot: 0, hour: 7, minute: 0, days: .weekdays))
        connect()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.records.count, 2, "what looks like ours there isn't")
        XCTAssertNil(SmartAlarmStrapSlot.slot(of: main, strapID: "strap", defaults: defaults))
        XCTAssertEqual(SmartAlarmStrapSlot.slot(of: main, strapID: "another", defaults: defaults), 1)
    }

    // MARK: Around its time

    func testNothingIsWrittenBeforeQuietUntil() {
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: now + 60, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertTrue(slot.isWorking, "a tick ends the wait")
        pass(59)
        XCTAssertEqual(strap.writes, [])
        pass(1)
        assertSaved(slot, wake(7, 0, workdays))
    }

    func testOneThatIsGoingOffIsLeftAlone() {
        let slot = saved(wake(7, 0, workdays))
        now = date(22, 6, 59, 45)
        slot.want(wake(7, 30, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .waitingForStrap)
        XCTAssertEqual(slot.held, wake(7, 0, workdays))
        pass(84)
        XCTAssertEqual(strap.writes.count, 1)
        pass(1)
        XCTAssertEqual(now, date(22, 7, 1, 10))
        assertSaved(slot, wake(7, 30, workdays))
    }

    func testOneThatRingsOnceIsNotWrittenADayLate() {
        makeSlot().want(wake(7, 0), quietUntil: nil, expires: date(22, 7))
        now = date(22, 7, 5)
        let slot = relaunch()
        XCTAssertEqual(slot.state, .none)
        connect()
        slot.want(wake(7, 0), quietUntil: nil, expires: date(22, 7))
        settle()
        XCTAssertEqual(slot.state, .none)
        XCTAssertEqual(strap.commands, [])
    }

    func testOneThatRangOnceIsTakenOffWhateverTheStrapMadeOfIt() {
        let kept = ZeppAlarm(slot: 0, hour: 7, minute: 0)
        let off = ZeppAlarm(slot: 0, hour: 7, minute: 0, isEnabled: false)
        let offWithItsDay = ZeppAlarm(slot: 0, hour: 7, minute: 0, days: .tuesday, isEnabled: false)
        let fates: [ZeppAlarm?] = [kept, off, offWithItsDay, nil]
        for fate in fates {
            startOver()
            let slot = saved(wake(7, 0), expires: date(22, 7))
            listen(to: slot)
            now = date(22, 7)
            if let fate { strap.put(fate) } else { strap.remove(0) }
            link?.announceChange()
            settle()
            slot.want(nil, quietUntil: nil, expires: nil)
            XCTAssertNil(slot.held, "nothing goes off any more")
            pass(69)
            XCTAssertEqual(strap.writes.count, 1, "it still vibrates")
            pass(1)
            XCTAssertEqual(slot.state, .none)
            XCTAssertEqual(strap.records, [:])
            XCTAssertEqual(strap.writes.count, fate == nil ? 1 : 2)
            XCTAssertFalse(said.contains(.changedElsewhere))
        }
    }

    func testTheSameTimeTomorrowIsWrittenAgain() {
        let slot = saved(wake(7, 0), expires: date(22, 7))
        now = date(22, 8)
        slot.want(wake(7, 0), quietUntil: nil, expires: date(23, 7))
        XCTAssertEqual(slot.state, .saving, "the one on the strap rang already")
        XCTAssertNil(slot.held)
        settle()
        assertSaved(slot, wake(7, 0))
        XCTAssertEqual(strap.writes.count, 2)
        XCTAssertEqual(strap.records.count, 1)
    }

    // MARK: Not alone on the strap

    func testItWaitsForAWriteThatIsNotOurs() {
        for succeeds in [true, false] {
            startOver()
            let slot = makeSlot()
            connect()
            link?.readAlarms()
            settle()
            strap.ack = succeeds ? 1 : nil
            strap.storesWrites = succeeds
            // The Alarms screen.
            XCTAssertNil(link?.addAlarm(hour: 9, minute: 15, days: .weekend, quiet: false))
            strap.ack = 1
            strap.storesWrites = true
            slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
            XCTAssertEqual(slot.state, .saving)
            XCTAssertTrue(slot.isWorking)
            XCTAssertEqual(strap.writes.count, 1, "one at a time")
            pass(5)
            XCTAssertEqual(slot.held, wake(7, 0, workdays))
            XCTAssertEqual(strap.records.count, succeeds ? 2 : 1)
        }
    }

    func testWithTenOnTheStrapThereIsNoRoom() {
        for each in 0..<ZeppAlarm.slotCount { strap.put(ZeppAlarm(slot: each, hour: 5, minute: each)) }
        let slot = makeSlot()
        connect()
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .noFreeSlot)
        XCTAssertFalse(slot.isWorking)
        XCTAssertEqual(strap.writes, [])
        strap.remove(4)
        link?.announceChange()
        settle()
        assertSaved(slot, wake(7, 0, workdays))
        XCTAssertEqual(strap.alarms[4], wake(7, 0, workdays))
    }

    func testASlotThatWasFreeAMomentAgo() {
        let slot = makeSlot()
        connect()
        link?.readAlarms()
        settle()
        strap.put(ZeppAlarm(slot: 0, hour: 6, minute: 10))   // Zepp, and the strap doesn't say so
        slot.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(strap.alarms, [0: wake(6, 10), 1: wake(7, 0, workdays)])
    }

    func testTheRehearsalHasASlotOfItsOwnAndLeavesTheAlarmAlone() {
        let alarm = makeSlot()
        let trial = makeSlot(rehearsal)
        connect()
        alarm.want(wake(7, 0, workdays), quietUntil: nil, expires: nil)
        deliver()   // its list, and the alarm goes out
        trial.want(wake(22, 2), quietUntil: nil, expires: date(21, 22, 1, 50))
        XCTAssertEqual(trial.state, .saving)
        XCTAssertTrue(trial.isWorking)
        XCTAssertEqual(strap.writes.count, 1, "one at a time")
        settle()
        assertSaved(alarm, wake(7, 0, workdays))
        assertSaved(trial, wake(22, 2))
        XCTAssertEqual(strap.alarms, [0: wake(7, 0, workdays), 1: wake(22, 2)])
        XCTAssertEqual(SmartAlarmStrapSlot.ownedSlots(strapID: strap.id, defaults: defaults), [0, 1])

        let before = strap.records[0]
        now = date(21, 22, 3, 10)
        trial.want(nil, quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(trial.state, .none)
        assertSaved(alarm, wake(7, 0, workdays))
        XCTAssertEqual(strap.records.count, 1)
        XCTAssertEqual(strap.records[0], before)
        XCTAssertEqual(strap.writes.count, 3)
    }

    func testShortcutsAlarmIsNeverOurs() {
        let slot = saved(wake(7, 0, workdays))
        // Ours was deleted elsewhere, and Shortcuts' alarm, the very same, got its slot.
        let store = StrapWakeAlarmStore(defaults: defaults)
        store.managed = ManagedStrapAlarm(strapID: strap.id, alarm: ZeppAlarm(slot: 0, hour: 7, minute: 0, days: .weekdays))
        slot.check()
        settle()
        XCTAssertEqual(slot.state, .changedElsewhere)
        slot.want(nil, quietUntil: nil, expires: nil)
        settle()
        XCTAssertEqual(slot.state, .none)
        XCTAssertEqual(strap.alarms, [0: wake(7, 0, workdays)])
    }

    // MARK: What the page makes of it

    /// Through the alarm's own controller. The strap has the alarm, is connected, and doesn't answer any more. Whatever the
    /// person changes then, the page may not take it for done, and offers to try again.
    func testThePageOfAStrapThatFellSilent() async throws {
        let folder = URL.temporaryDirectory.appending(path: "\(suite)-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        now = date(21, 15)
        let alarm = SmartAlarmController(.init(
            defaults: defaults, clock: { [unowned self] in self.now }, calendar: { home }, strapInUse: { true }, bedtime: { nil },
            slot: { [unowned self] in self.makeSlot($0) }, sounder: FakeSounder(), awake: FakeAwake(), noticeCenter: FakeNoticeCenter(),
            nights: SmartAlarmNights(defaults: defaults, folder: folder), syncAfterNight: {}, ticksByItself: false))
        func page() -> SmartAlarmStory { .tell(alarm.snapshot, at: now, calendar: home) }
        func assertOffersToTryAgain(_ headline: String, line: UInt = #line) {
            XCTAssertEqual(page().headline, .init(tone: .attention, text: headline), line: line)
            XCTAssertEqual(page().action, .storeOnStrapAgain, line: line)
        }
        let on = SmartWakeSettings(isOn: true, minuteOfDay: 7 * 60, weekdays: workdays)
        var earlier = on, off = on
        earlier.minuteOfDay = 6 * 60
        off.isOn = false
        let still = "The strap still vibrates at \(SmartAlarmNotice.clock(date(22, 7)))"
        let changes: [(change: () -> Void, unanswered: String, confirmed: String)] = [
            ({ alarm.save(earlier) }, "Save the alarm on the strap again", "Saved. Not tested yet"),
            ({ alarm.skip() }, still, "No alarm tomorrow"),
            ({ alarm.save(off) }, still, "The alarm is off")]

        connect()
        alarm.strapIsReady(try XCTUnwrap(link))
        for each in changes {
            alarm.save(on)
            alarm.unskip()
            settle()
            XCTAssertEqual(alarm.slot.state, .saved(checkedAt: now))
            strap.answersReads = false
            each.change()
            pass(60)
            await alarm.phone.settled()
            assertOffersToTryAgain(each.unanswered)
            alarm.actions.writeAgain()
            XCTAssertEqual(page().headline?.text, "Saving to the strap…")
            strap.answersReads = true
            pass(20)
            XCTAssertEqual(page().headline?.text, each.confirmed)
        }
        XCTAssertEqual(page().detail, "Nothing will vibrate or go off.")

        // This time the deletion went out before the strap fell silent. Nobody knows whether it got there.
        alarm.save(on)
        settle()
        alarm.save(off)
        strap.ack = nil
        strap.storesWrites = false
        strap.answersReads = false
        settle()   // the list it had still sent, and the deletion goes out
        pass(65)
        XCTAssertEqual(strap.writes.last, [0x05, 0x01, 0])
        assertOffersToTryAgain("The alarm is off")
        XCTAssertEqual(page().detail, "The strap didn't confirm it.")
        await alarm.phone.settled()
        await alarm.notices.settled()
    }

    // MARK: Whatever happens

    /// Evenings full of accidents: answers that never come, links that drop, an app that ends, Zepp in between. Nobody
    /// else's alarm changes, and once things are calm the strap has what is wanted, once.
    func testNobodyElsesAlarmChangesAndTheWishGetsThere() {
        for seed in UInt64(1)...60 {
            startOver()
            accidents(seed: seed)
        }
    }

    private func accidents(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        let wishes: [SmartWakeStrapAlarm?] = [nil, wake(7, 0, workdays), wake(7, 0, [2, 4]), wake(7, 30, workdays),
                                              wake(7, 0, [3], on: false)]
        var wish: SmartWakeStrapAlarm?
        // Theirs are all at five, ours never.
        var theirs: [UInt8: [UInt8]] = [:]
        _ = makeSlot()
        for _ in 0..<50 {
            switch Int.random(in: 0..<16, using: &random) {
            case 0...3:
                wish = wishes.randomElement(using: &random)!
                slots[0].want(wish, quietUntil: nil, expires: nil)
                if Bool.random(using: &random) { settle() }
            case 4, 5:
                connect(setsClock: Int.random(in: 0..<8, using: &random) > 0)
            case 6:
                _ = link?.deliver()
                drop()
            case 7:
                drop()
                _ = relaunch()
            case 8, 9:
                settle()
                let slot = UInt8.random(in: 0..<ZeppAlarm.slotCount, using: &random)
                if theirs[slot] != nil {
                    strap.remove(slot)
                } else if strap.records[slot] == nil, theirs.count < 6 {
                    strap.put(ZeppAlarm(slot: slot, hour: 5, minute: slot))
                }
                theirs = strap.records.filter { $0.value[2] == 5 }
                if Bool.random(using: &random) { link?.announceChange() }
            case 10:
                strap.ack = [1, 1, 2, nil].randomElement(using: &random)!
                strap.storesWrites = Bool.random(using: &random)
                strap.answersReads = Int.random(in: 0..<4, using: &random) > 0
            case 11:
                slots[0].check()
            case 12:
                slots[0].writeAgain()
            default:
                pass(Int.random(in: 1...12, using: &random))
            }
            XCTAssertEqual(strap.records.filter { $0.value[2] == 5 }, theirs, "seed \(seed)")
        }

        strap.ack = 1
        strap.storesWrites = true
        strap.answersReads = true
        connect()
        pass(10)
        slots[0].writeAgain()
        settle()
        let slot = slots[0]
        let ours = strap.alarms.values.filter { $0.hour != 5 }
        XCTAssertFalse(slot.isWorking, "seed \(seed)")
        XCTAssertEqual(ours.filter(\.isEnabled), [wish].compactMap { $0 }.filter(\.isEnabled), "seed \(seed)")
        XCTAssertLessThanOrEqual(ours.count, wish == nil ? 0 : 1, "seed \(seed)")
        XCTAssertEqual(slot.held, ours.first, "seed \(seed)")
        XCTAssertEqual(slot.state, wish == nil ? .none : .saved(checkedAt: now), "seed \(seed)")
        XCTAssertEqual(strap.records.filter { $0.value[2] == 5 }, theirs, "seed \(seed)")
    }
}
