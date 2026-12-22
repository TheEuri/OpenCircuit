import AVFoundation
import OpenCircuitKit
import UserNotifications
import XCTest
#if canImport(AlarmKit)
import AlarmKit
#endif
@testable import OpenCircuit

/// The iPhone's alarms: what iOS is given, in which order, and what is never taken away.
@MainActor
final class SmartAlarmPhoneTests: XCTestCase {
    private var defaults = UserDefaults.standard
    private var sounder = FakeSounder()
    private let now = Date(timeIntervalSince1970: 1_766_400_000)
    private let tuesday = SmartWakePhoneAlarm.When.weekly(weekday: 3, minuteOfDay: 422)
    private let wednesday = SmartWakePhoneAlarm.When.weekly(weekday: 4, minuteOfDay: 422)

    override func setUp() async throws {
        let suite = "SmartAlarmPhoneTests"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        sounder = FakeSounder()
    }

    private func makePhone() -> SmartAlarmPhone { SmartAlarmPhone(sounder: sounder, defaults: defaults, clock: { self.now }) }

    private var savedIDs: Set<UUID> {
        struct Saved: Decodable { struct Alarm: Decodable { let id: UUID }; let alarm: Alarm }
        let data = defaults.data(forKey: SmartAlarmPhone.key) ?? Data()
        return Set(((try? JSONDecoder().decode([Saved].self, from: data)) ?? []).map(\.alarm.id))
    }

    func testTheNewAlarmIsThereBeforeTheOldOneGoes() async {
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        phone.want([wednesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(sounder.log, "++-")
        XCTAssertEqual(sounder.whens, [wednesday])
        XCTAssertEqual(phone.state(of: .alarm), .ready)
        phone.want([], for: .alarm)
        await phone.settled()
        XCTAssertTrue(sounder.whens.isEmpty)
        XCTAssertEqual(phone.state(of: .alarm), .off)
        XCTAssertTrue(savedIDs.isEmpty)
    }

    func testAskingForTheSameAgainDoesNothing() async {
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        phone.want([tuesday], for: .alarm)
        phone.check()
        await phone.settled()
        XCTAssertEqual(sounder.log, "+")
        // Nor does the next launch.
        let next = makePhone()
        next.want([tuesday], for: .alarm)
        await next.settled()
        XCTAssertEqual(sounder.log, "+")
    }

    /// Ended between the two, the app would leave an alarm it can't remove.
    func testAnIdentifierIsStoredBeforeIOSGetsIt() async {
        let phone = makePhone()
        var wasStored = false
        sounder.onAdd = { id in wasStored = self.savedIDs.contains(id) }
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        XCTAssertTrue(wasStored)
    }

    func testAnAlarmNobodyKnowsGoes() async {
        sounder.plant(wednesday)
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(sounder.whens, [tuesday])
    }

    func testOnlyThePersonSilencesAnAlarmThatIsGoingOff() async {
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        sounder.sounding = Set(sounder.alarms.keys)
        phone.want([wednesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(sounder.whens, [tuesday, wednesday])
        phone.want([wednesday], for: .alarm, silencing: true)
        await phone.settled()
        XCTAssertEqual(sounder.whens, [wednesday])
        XCTAssertTrue(sounder.sounding.isEmpty)
    }

    func testAnAlarmIOSDroppedIsSetAgain() async throws {
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        sounder.forget(try XCTUnwrap(sounder.alarms.keys.first))
        phone.check()
        await phone.settled()
        XCTAssertEqual(sounder.whens, [tuesday])
    }

    /// A one-time alarm that went off and was stopped is over. Set again it would sound at once.
    func testAMomentThatHasPassedIsNotSetAgain() async throws {
        let phone = makePhone()
        phone.want([.once(now.addingTimeInterval(-60))], for: .alarm)
        await phone.settled()
        XCTAssertEqual(sounder.log, "")
    }

    func testWithoutPermissionNothingIsPromised() async {
        sounder.answer = .notAsked
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .notAllowed(.notAsked))
        XCTAssertTrue(sounder.whens.isEmpty)
        let answer = await phone.askPermission()
        await phone.settled()
        XCTAssertEqual(answer, .allowed)
        XCTAssertEqual(phone.state(of: .alarm), .ready)
        XCTAssertEqual(sounder.whens, [tuesday])

        // Taken away in Settings: what iOS holds stays, but it isn't called ready.
        sounder.answer = .denied
        phone.check()
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .notAllowed(.denied))
        XCTAssertEqual(sounder.whens, [tuesday])
    }

    /// One alarm too many is the safe side.
    func testARefusedAlarmLeavesTheOldOne() async {
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        sounder.refuses = true
        phone.want([wednesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .failed)
        XCTAssertEqual(sounder.whens, [tuesday])
        sounder.refuses = false
        phone.want([wednesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .ready)
        XCTAssertEqual(sounder.whens, [wednesday])
    }

    /// Also when the person made the change. Only what they want quiet goes.
    func testARefusedAlarmLeavesTheOldOneAfterAChangeByThePersonToo() async {
        let phone = makePhone()
        phone.want([tuesday, wednesday], for: .alarm)
        await phone.settled()
        sounder.refuses = true
        phone.want([.weekly(weekday: 3, minuteOfDay: 392), .weekly(weekday: 4, minuteOfDay: 392)], for: .alarm, silencing: true)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .failed)
        XCTAssertEqual(sounder.whens, [tuesday, wednesday])

        // `now` is a Monday: Tuesday is skipped, so its next one is eight days away.
        let calendar = Calendar.current, next = now.addingTimeInterval(8 * 86_400)
        let day = SmartWakePhoneAlarm.When.weekly(weekday: calendar.component(.weekday, from: next), minuteOfDay: 422)
        sounder.refuses = false
        phone.want([day], for: .alarm)
        await phone.settled()
        sounder.refuses = true
        phone.want([.once(next)], for: .alarm, silencing: true)
        await phone.settled()
        XCTAssertTrue(sounder.whens.isEmpty, "a skipped morning is quiet even when the ones after it were refused")
    }

    /// The person allows it in Settings and puts the iPhone down.
    func testAPermissionGivenInSettingsIsNoticedAtTheNextLook() async {
        sounder.answer = .denied
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .notAllowed(.denied))
        sounder.answer = .allowed
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .ready)
        XCTAssertEqual(sounder.whens, [tuesday])
    }

    /// Around the wake-up time nobody asks for anything, and the alarm goes off all the same.
    func testALaunchThatMayNotTouchTheAlarmsStillKnowsThem() async {
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        let next = makePhone()
        next.check()
        await next.settled()
        XCTAssertEqual(next.state(of: .alarm), .ready)
        XCTAssertEqual(next.state(of: .rehearsal), .off)
        XCTAssertEqual(sounder.whens, [tuesday])
    }

    func testIOSThatDoesNotSayIsAFailure() async {
        sounder.isMute = true
        let phone = makePhone()
        phone.want([tuesday], for: .alarm)
        await phone.settled()
        XCTAssertEqual(phone.state(of: .alarm), .failed)
    }

    func testEachPurposeKeepsItsOwn() async {
        let phone = makePhone()
        let soon = SmartWakePhoneAlarm.When.once(now.addingTimeInterval(120))
        phone.want([tuesday], for: .alarm)
        phone.want([soon], for: .rehearsal, silencing: true)
        await phone.settled()
        XCTAssertEqual(sounder.whens, [tuesday, soon])
        phone.want([], for: .rehearsal, silencing: true)
        await phone.settled()
        XCTAssertEqual(sounder.whens, [tuesday])
    }

    // MARK: What iOS is told

    /// A weekday off by one, or the hour in the minute's place, would leave everything green and the iPhone silent.
    func testTheNotificationComesOnItsWeekdayAtItsMinute() throws {
        let calendar = Calendar.current
        for weekday in 1...7 {
            let trigger = SmartAlarmNotificationSounder.trigger(.weekly(weekday: weekday, minuteOfDay: 422))
            XCTAssertTrue(trigger.repeats)
            let next = try XCTUnwrap(trigger.nextTriggerDate())
            let parts = calendar.dateComponents([.weekday, .hour, .minute], from: next)
            XCTAssertEqual([parts.weekday, parts.hour, parts.minute], [weekday, 7, 2])
        }
        let soon = Date(timeIntervalSinceReferenceDate: ((Date().timeIntervalSinceReferenceDate + 7200) / 60).rounded() * 60)
        let once = SmartAlarmNotificationSounder.trigger(.once(soon))
        XCTAssertFalse(once.repeats)
        XCTAssertEqual(try XCTUnwrap(once.nextTriggerDate()).timeIntervalSince(soon), 0, accuracy: 1)
    }

    #if canImport(AlarmKit)
    func testTheSystemsAlarmGoesOffOnItsWeekdayAtItsMinute() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("notifications until then") }
        let days: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        for (index, day) in days.enumerated() {
            guard case .relative(let schedule) = SmartAlarmKitSounder.schedule(.weekly(weekday: index + 1, minuteOfDay: 422)),
                  case .weekly(let repeats) = schedule.repeats else { return XCTFail("weekday \(index + 1)") }
            XCTAssertEqual(schedule.time.hour, 7)
            XCTAssertEqual(schedule.time.minute, 2)
            XCTAssertEqual(repeats, [day])
        }
        // Tomorrow's follows the iPhone into another time zone. One in ten seconds, or next week's, is a moment.
        let calendar = Calendar.current
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 7, minute: 2)))
        guard case .relative(let once) = SmartAlarmKitSounder.schedule(.once(morning), at: morning.addingTimeInterval(-9 * 3600)),
              case .never = once.repeats else { return XCTFail("tomorrow's") }
        XCTAssertEqual(once.time.hour, 7)
        XCTAssertEqual(once.time.minute, 2)
        for ahead in [10, 60, 7 * 86_400] as [TimeInterval] {
            guard case .fixed(let date) = SmartAlarmKitSounder.schedule(.once(morning), at: morning.addingTimeInterval(-ahead)) else {
                return XCTFail("\(ahead) s ahead")
            }
            XCTAssertEqual(date, morning)
        }
    }
    #endif

    /// Allowed quietly, or without its sound, a notification wakes nobody.
    func testAPermissionWithoutWhatItTakesIsNone() {
        typealias Permission = SmartAlarmPhonePermission
        XCTAssertEqual(Permission(.authorized, isEnough: true), .allowed)
        XCTAssertEqual(Permission(.authorized, isEnough: false), .denied)
        XCTAssertEqual(Permission(.provisional, isEnough: true), .notAsked, "iOS still asks")
        XCTAssertEqual(Permission(.notDetermined, isEnough: false), .notAsked)
        XCTAssertEqual(Permission(.denied, isEnough: true), .denied)
    }

    /// Neither is in the original app. Lost in a merge, the app would be suspended at night and iOS would refuse every alarm.
    func testTheAppMayPlayInTheBackgroundAndAskForAlarms() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual((info["UIBackgroundModes"] as? [String])?.contains("audio"), true)
        XCTAssertFalse((info["NSAlarmKitUsageDescription"] as? String ?? "").isEmpty)
    }

    // MARK: The silence

    /// Through the silent switch, and next to whatever else is playing.
    func testTheSilenceIsPlayedBesideOtherSound() {
        let silence = SmartAlarmSilence(), session = AVAudioSession.sharedInstance()
        silence.start()
        defer { silence.stop() }
        XCTAssertTrue(silence.isOn)
        XCTAssertEqual(session.category, .playback)
        XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
        silence.stop()
        XCTAssertFalse(silence.isOn)
    }

    func testTheSilenceIsASoundIOSCanPlay() throws {
        let player = try AVAudioPlayer(data: SmartAlarmSilence.silence)
        XCTAssertEqual(player.duration, 30, accuracy: 0.1)
        XCTAssertEqual(player.numberOfChannels, 1)
    }

    // MARK: The notices

    func testOnlyTheButtonAnswersAndOnlyForItsMorning() {
        let deadline = now.addingTimeInterval(600)
        let called = SmartAlarmNotice.called(at: now, deadline: deadline)
        XCTAssertEqual(called.content.categoryIdentifier, SmartAlarmNotice.awakeCategory)
        XCTAssertNil(called.content.sound, "the strap wakes, the notice only answers")
        XCTAssertEqual(SmartAlarmNotice.awakeDeadline(action: SmartAlarmNotice.awakeAction, userInfo: called.content.userInfo), deadline)
        XCTAssertNil(SmartAlarmNotice.awakeDeadline(action: "com.apple.UNNotificationDefaultActionIdentifier",
                                                    userInfo: called.content.userInfo))
        XCTAssertNil(SmartAlarmNotice.awakeDeadline(action: SmartAlarmNotice.awakeAction, userInfo: [:]))
        XCTAssertEqual(SmartAlarmNotice.evening(deadline: deadline).content.categoryIdentifier, "")
    }

    func testOneNoticeOfAKindForEachMorning() {
        let deadline = now.addingTimeInterval(600)
        XCTAssertEqual(SmartAlarmNotice.called(at: now, deadline: deadline).identifier,
                       SmartAlarmNotice.called(at: now.addingTimeInterval(60), deadline: deadline).identifier)
        XCTAssertNotEqual(SmartAlarmNotice.called(at: now, deadline: deadline).identifier,
                          SmartAlarmNotice.called(at: now, deadline: deadline.addingTimeInterval(86_400)).identifier)
        XCTAssertNotEqual(SmartAlarmNotice.evening(deadline: deadline).identifier, SmartAlarmNotice.closed(deadline: deadline).identifier)
    }

    func testTheNightsOwnFileKeepsAWeek() throws {
        let folder = URL.temporaryDirectory.appending(path: "SmartAlarmPhoneTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let nights = SmartAlarmNights(defaults: defaults, folder: folder)
        for day in 0..<9 {
            let deadline = now.addingTimeInterval(TimeInterval(day) * 86_400)
            nights.open(deadline)
            for second in 0..<40 { nights.add(bpm: 50, at: deadline.addingTimeInterval(TimeInterval(second))) }
            nights.add(event: "closed", at: deadline.addingTimeInterval(41))
            nights.close()
        }
        XCTAssertEqual(nights.files.count, SmartAlarmNights.filesKept)
        let last = now.addingTimeInterval(8 * 86_400)
        XCTAssertEqual(nights.readings(of: last, since: last.addingTimeInterval(30)).count, 10)
        XCTAssertTrue(nights.readings(of: now, since: .distantPast).isEmpty, "the oldest are gone")
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // And without another night they go one by one.
        nights.removeOld(at: last.addingTimeInterval(5 * 86_400))
        XCTAssertEqual(nights.files.count, 3)
        nights.removeOld(at: last.addingTimeInterval(8 * 86_400))
        XCTAssertTrue(nights.files.isEmpty)
    }
}
