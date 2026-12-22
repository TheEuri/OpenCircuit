import XCTest
import OpenCircuitKit
@testable import OpenCircuit

/// A strap for the player alone. While it understands, it answers every start and every question; a login takes half
/// a second, and one that works makes it understand again.
private struct Stand {
    static let start = Date(timeIntervalSince1970: 1_789_945_200)

    private(set) var player: StrapCallPlayer
    var understands = true
    var loginsWork = true
    /// False: a login works, but the answer that would prove it gets lost.
    var loginsAreProved = true
    var loginTakes: TimeInterval = 0.5
    var answersAfter: TimeInterval = 0.1
    /// This strap answers our own `06` with a `07`.
    var echoesStops = false

    private(set) var sent: [(command: StrapCallPlayer.Command, at: TimeInterval)] = []
    private(set) var firstAnswer: TimeInterval?
    private(set) var results: [StrapCallResult] = []
    private(set) var endedAt: TimeInterval?
    private(set) var isVibrating = false

    private enum Reply { case started, capabilities, stopped, login(works: Bool) }
    private var onTheWay: [(at: Date, reply: Reply)] = []
    private var now = Stand.start

    init(_ pulses: [SmartWakePulse], quietAt: TimeInterval? = nil, owesStop: Bool = false) {
        player = StrapCallPlayer(pulses, quietAt: quietAt.map { Stand.start.addingTimeInterval($0) }, owesStop: owesStop)
    }

    var starts: [TimeInterval] { sent.filter { $0.command == .startMotor }.map { $0.at } }
    var commands: [StrapCallPlayer.Command] { sent.map { $0.command } }
    var logins: [TimeInterval] { sent.filter { $0.command == .logIn }.map { $0.at } }

    mutating func begin(loginIsDead: Bool = false) { take(player.begin(now: now, loginIsDead: loginIsDead)) }
    mutating func stop() { take(player.stop(now: now)) }
    mutating func linkLost() { take(player.linkLost()) }

    /// Another app logs in, and this one hears it.
    mutating func otherLogin() {
        understands = false
        take(player.otherLogin(now: now))
    }

    mutating func strapStopsByItself() {
        isVibrating = false
        take(player.strapStopped(now: now))
    }

    /// On to `seconds` after the start, through everything that is due on the way.
    mutating func run(to seconds: TimeInterval) {
        let end = Stand.start.addingTimeInterval(seconds)
        for turn in 0... {
            var due = onTheWay.map { $0.at }
            if let deadline = player.nextDeadline { due.append(deadline) }
            guard let next = due.min(), next <= end else { break }
            guard turn < 5_000 else {
                XCTFail("the player keeps asking for time and does nothing with it")
                break
            }
            now = max(now, next)
            if let index = onTheWay.firstIndex(where: { $0.at <= now }) {
                let arrived = onTheWay.remove(at: index)
                hear(arrived.reply)
            } else {
                take(player.tick(now: now))
            }
        }
        now = max(now, end)
    }

    /// iOS had suspended the app: nothing ran in between, and everything that is due comes now.
    mutating func wakeUp(at seconds: TimeInterval) {
        now = Stand.start.addingTimeInterval(seconds)
        take(player.tick(now: now))
    }

    private mutating func hear(_ reply: Reply) {
        switch reply {
        case .started: take(player.answered(now: now))
        case .capabilities: take(player.proved(now: now))
        case .stopped: take(player.strapStopped(now: now))
        case .login(let works):
            if works { understands = true }
            take(player.loggedIn(works && loginsAreProved, now: now))
        }
    }

    private mutating func take(_ out: StrapCallPlayer.Output) {
        for command in out.commands {
            sent.append((command, now.timeIntervalSince(Stand.start)))
            switch command {
            case .logIn:
                onTheWay.append((now.addingTimeInterval(loginTakes), .login(works: loginsWork)))
            case .startMotor where understands:
                isVibrating = true
                onTheWay.append((now.addingTimeInterval(answersAfter), .started))
            case .stopMotor where understands:
                isVibrating = false
                if echoesStops { onTheWay.append((now.addingTimeInterval(answersAfter), .stopped)) }
            case .ask where understands:
                onTheWay.append((now.addingTimeInterval(answersAfter), .capabilities))
            case .startMotor, .stopMotor, .ask:
                break
            }
        }
        if let at = out.firstAnswer { firstAnswer = at.timeIntervalSince(Stand.start) }
        if let result = out.result {
            results.append(result)
            endedAt = now.timeIntervalSince(Stand.start)
        }
    }
}

/// The call of the smart wake alarm on the strap's motor, without a session: what goes out and when, what the
/// caller is told, and that the motor is never left running.
final class StrapCallPlayerTests: XCTestCase {

    // MARK: The pattern

    func testEveryPulseStartsAndStopsOnTimeAndIsCounted() {
        for pattern in SmartWakePattern.allCases {
            var strap = Stand(pattern.call)
            strap.begin()
            strap.run(to: 120)

            XCTAssertEqual(strap.starts, pattern.call.map(\.start), "\(pattern)")
            let stops = strap.sent.filter { $0.command == .stopMotor }.map { $0.at }
            XCTAssertEqual(stops, pattern.call.map(\.end), "\(pattern)")
            let count = pattern.call.count
            XCTAssertEqual(strap.results, [StrapCallResult(sent: count, answered: count, logins: 0, end: .finished)])
            XCTAssertEqual(strap.firstAnswer ?? 0, 0.1, accuracy: 0.001)
            XCTAssertEqual(strap.endedAt, pattern.call.last?.end, "the caller doesn't wait for the last stop's proof")
            XCTAssertEqual(strap.commands.suffix(2), [.stopMotor, .ask], "which is asked for right away")
            XCTAssertTrue(strap.player.isOver)
            XCTAssertFalse(strap.player.owesStop)
            XCTAssertFalse(strap.isVibrating)
        }
    }

    /// The rhythm is the phone's: a strap that answers late bends nothing.
    func testALateAnswerMovesNoPulse() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.answersAfter = 0.9
        strap.begin()
        strap.run(to: 120)
        XCTAssertEqual(strap.starts, SmartWakePattern.pulsed.call.map(\.start))
        XCTAssertEqual(strap.results.first?.end, .finished)
        XCTAssertEqual(strap.results.first?.logins, 0)
    }

    /// Pulses missed while the app didn't run are left out, never played all at once.
    func testPulsesMissedInASuspensionAreLeftOut() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.begin()
        strap.run(to: 0.2)
        strap.wakeUp(at: 10.2)
        XCTAssertEqual(strap.commands, [.startMotor, .stopMotor, .startMotor], "the late stop, then the pulse of now")
        strap.run(to: 11.2)
        XCTAssertEqual(strap.starts.map { $0.rounded(.down) }, [0, 10, 11])
        strap.wakeUp(at: 12.3)
        XCTAssertEqual(strap.starts.count, 3, "with a fifth of a second left, a pulse isn't worth starting")
    }

    func testAnEmptyPatternIsOverAtOnce() {
        var strap = Stand([])
        strap.begin()
        XCTAssertEqual(strap.results, [StrapCallResult()])
        XCTAssertTrue(strap.sent.isEmpty)
        XCTAssertTrue(strap.player.isOver)
    }

    // MARK: Logging in

    /// Another app logged in and nobody heard it. The first run tells, and the login fits in the pause after it.
    func testARunWithoutAnAnswerLogsInAndTheNextRunGoesOn() {
        for pattern in SmartWakePattern.allCases {
            var strap = Stand(pattern.call)
            strap.understands = false
            strap.begin()
            strap.run(to: 120)
            let run = pattern.sample.count
            XCTAssertEqual(strap.logins, pattern.sample.suffix(1).map(\.end))
            XCTAssertEqual(strap.starts, pattern.call.map(\.start), "no pulse is lost to the login")
            XCTAssertEqual(strap.results, [StrapCallResult(sent: pattern.call.count, answered: pattern.call.count - run,
                                                           logins: 1, end: .finished)])
            XCTAssertEqual(strap.firstAnswer ?? 0, 7.1, accuracy: 0.001)
            XCTAssertFalse(strap.isVibrating)
        }
    }

    func testOneLoginPerRunAndThreePerCallThenItSaysSo() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.understands = false
        strap.loginsWork = false
        strap.loginTakes = 3
        strap.begin()
        strap.run(to: 120)
        XCTAssertEqual(strap.logins.prefix(3), [5.5, 12.5, 19.5])
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 18, answered: 0, logins: 3, end: .noAnswer)],
                       "it goes on vibrating between the logins: only the answers may be missing")
        XCTAssertEqual(strap.endedAt, 26.5)
        XCTAssertEqual(strap.logins.count, 4, "one more, to get the last stop through")
        XCTAssertTrue(strap.player.isOver)
        XCTAssertTrue(strap.player.owesStop, "nobody knows whether the motor stopped")
    }

    /// Another app logs in once more after the last login of the call: nothing is left to do about it but to go on.
    func testALoginOfAnotherAppAfterTheLastOfOursEndsTheCallARunLater() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.begin()
        for second in [2.75, 9.75, 16.75, 23.75] {
            strap.run(to: second)
            strap.otherLogin()
        }
        strap.run(to: 120)
        XCTAssertEqual(strap.logins.prefix(3), [3.75, 10.75, 17.75])
        XCTAssertEqual(strap.results.map(\.end), [.noAnswer])
        XCTAssertEqual(strap.endedAt, 33.5, "the run it cut short had answers, the one after it has none")
        XCTAssertEqual(strap.results.first?.logins, 3)
        XCTAssertFalse(strap.isVibrating, "the login for the last stop comes on top")
        XCTAssertFalse(strap.player.owesStop)
    }

    /// The person feels the whole pattern: a login that is known to be dead is settled first.
    func testAKnownDeadLoginIsReplacedBeforeTheFirstPulse() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.understands = false
        strap.begin(loginIsDead: true)
        XCTAssertEqual(strap.commands, [.logIn])
        strap.run(to: 120)
        XCTAssertEqual(strap.starts, SmartWakePattern.steady.call.map { $0.start + 0.5 })
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 8, answered: 8, logins: 1, end: .finished)])
    }

    /// Vibrating is tried even when no login works: the answers may be all that is missing.
    func testItVibratesEvenWhenTheFirstLoginFails() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.loginsWork = false
        strap.begin(loginIsDead: true)
        strap.run(to: 120)
        XCTAssertGreaterThan(strap.results.first?.answered ?? 0, 5)
        XCTAssertEqual(strap.results.first?.end, .finished)
    }

    func testAnotherLoginInTheMiddleOfAPulseIsAnsweredWithOurs() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.begin()
        strap.run(to: 3)
        strap.otherLogin()
        strap.run(to: 3.9)
        XCTAssertTrue(strap.logins.isEmpty, "not at once: two logins together spoil each other")
        strap.run(to: 5)
        XCTAssertEqual(strap.logins, [4])
        XCTAssertEqual(strap.commands, [.startMotor, .logIn, .stopMotor, .startMotor],
                       "the pulse it interrupted is stopped first, and then goes on")
        strap.run(to: 120)
        XCTAssertEqual(strap.starts, [0, 4.5, 7, 14, 21, 28, 35, 42, 49])
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 9, answered: 9, logins: 1, end: .finished)])
        XCTAssertFalse(strap.isVibrating)
    }

    // MARK: The last stop

    func testAnotherLoginDuringTheLastPulseStillEndsWithAStopThatCounts() {
        var strap = Stand(SmartWakePattern.steady.sample)
        strap.begin()
        strap.run(to: 5.8)
        strap.otherLogin()
        strap.run(to: 6.5)
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 1, answered: 1, logins: 0, end: .finished)])
        XCTAssertTrue(strap.isVibrating, "the strap couldn't read that stop")
        XCTAssertFalse(strap.player.isOver)
        strap.run(to: 10)
        XCTAssertFalse(strap.isVibrating)
        XCTAssertTrue(strap.player.isOver)
        XCTAssertFalse(strap.player.owesStop)
    }

    func testAStopNobodyConfirmsIsSentAgainAfterALogin() {
        var strap = Stand(SmartWakePattern.steady.sample)
        strap.begin()
        strap.run(to: 5.9)
        strap.understands = false
        strap.run(to: 8.9)
        XCTAssertEqual(strap.commands, [.startMotor, .stopMotor, .ask])
        strap.run(to: 20)
        XCTAssertEqual(strap.commands, [.startMotor, .stopMotor, .ask, .logIn, .stopMotor, .ask])
        XCTAssertFalse(strap.isVibrating)
        XCTAssertFalse(strap.player.owesStop)
    }

    func testAStopThatNeverGetsThroughStaysOwed() {
        var strap = Stand(SmartWakePattern.steady.sample)
        strap.loginsWork = false
        strap.begin()
        strap.run(to: 5.9)
        strap.understands = false
        strap.run(to: 60)
        XCTAssertTrue(strap.player.isOver, "it doesn't try for ever")
        XCTAssertTrue(strap.player.owesStop)

        var next = Stand(SmartWakePattern.steady.sample, owesStop: true)
        next.begin()
        XCTAssertEqual(next.commands, [.stopMotor, .startMotor], "the call after it pays")
    }

    // MARK: Ending early

    func testStoppingEndsThePulseAndProvesIt() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.begin()
        strap.run(to: 3)
        strap.stop()
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 1, answered: 1, logins: 0, end: .stopped)])
        strap.run(to: 120)
        XCTAssertEqual(strap.commands, [.startMotor, .stopMotor, .ask])
        XCTAssertEqual(strap.results.count, 1)
        XCTAssertFalse(strap.isVibrating)
        XCTAssertTrue(strap.player.isOver)
    }

    func testStoppingInTheMiddleOfALoginWaitsForItWithTheStop() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.begin()
        strap.run(to: 3)
        strap.otherLogin()
        strap.run(to: 4.2)
        strap.stop()
        XCTAssertEqual(strap.results.first?.end, .stopped, "the caller hears at once")
        XCTAssertTrue(strap.isVibrating)
        strap.run(to: 10)
        XCTAssertFalse(strap.isVibrating)
        XCTAssertEqual(strap.starts, [0], "nothing starts again")
        XCTAssertTrue(strap.player.isOver)
    }

    func testTheStrapStoppingByItselfEndsTheCall() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.begin()
        strap.run(to: 3)
        strap.strapStopsByItself()
        strap.run(to: 120)
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 1, answered: 1, logins: 0, end: .stoppedOnStrap)])
        XCTAssertEqual(strap.commands, [.startMotor, .stopMotor, .ask], "its start is still paired with a stop")
    }

    /// Nobody knows whether the strap answers our own `06` with a `07`. If it does, that ends nothing.
    func testAStrapThatAnswersEveryStopDoesNotEndTheCall() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.echoesStops = true
        strap.begin()
        strap.run(to: 120)
        XCTAssertEqual(strap.results.first, StrapCallResult(sent: 48, answered: 48, logins: 0, end: .finished))
    }

    /// Another app's login had swallowed the stops before. A strap that said nothing to those can still be one that
    /// answers every stop it reads, and the first answer after our login ends nothing.
    func testStopsTheStrapCouldNotReadSayNothingAboutIt() {
        for (pattern, works, isProved) in [(SmartWakePattern.pulsed, true, true), (.pulsed, true, false), (.steady, false, true)] {
            var strap = Stand(pattern.call)
            strap.echoesStops = true
            strap.understands = false
            strap.loginsWork = works
            strap.loginsAreProved = isProved
            strap.begin()
            strap.run(to: 10)
            strap.loginsWork = true
            strap.loginsAreProved = true
            strap.run(to: 120)
            XCTAssertEqual(strap.results.map(\.end), [.finished], "\(pattern), first login works: \(works), proved: \(isProved)")
        }
    }

    /// A login that ends during a pulse is followed by the owed stop, and a third of a second later by the pulse's own.
    func testTwoStopsCloseTogetherMayBothBeAnswered() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.echoesStops = true
        strap.answersAfter = 0.4
        strap.loginTakes = 1.1875
        strap.begin()
        strap.run(to: 0.9375)
        strap.otherLogin()
        strap.run(to: 120)
        XCTAssertTrue(strap.starts.contains(3.125), "the pulse that was due is taken up")
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 47, answered: 46, logins: 1, end: .finished)])
    }

    /// If it doesn't, a `07` between two short pulses is the strap's own.
    func testAStrapThatAnswersNoStopIsHeardBetweenTwoPulses() {
        var strap = Stand(SmartWakePattern.pulsed.call)
        strap.begin()
        strap.run(to: 3.7)
        strap.strapStopsByItself()
        XCTAssertEqual(strap.results.first?.end, .stoppedOnStrap)
    }

    func testALostLinkOwesTheStop() {
        var strap = Stand(SmartWakePattern.steady.call)
        strap.begin()
        strap.run(to: 3)
        strap.linkLost()
        XCTAssertEqual(strap.results, [StrapCallResult(sent: 1, answered: 1, logins: 0, end: .linkLost)])
        XCTAssertTrue(strap.player.owesStop)
        XCTAssertTrue(strap.player.isOver)
        XCTAssertNil(strap.player.nextDeadline)
    }

    // MARK: The quiet minute around the strap's own alarm

    func testTheCallEndsInTimeForTheQuietMinute() {
        for pattern in SmartWakePattern.allCases {
            var strap = Stand(pattern.call, quietAt: 40)
            strap.begin()
            strap.run(to: 120)
            XCTAssertEqual(strap.endedAt, 30, "\(pattern)")
            XCTAssertEqual(strap.results.first?.end, .stopped)
            XCTAssertLessThan(strap.sent.last?.at ?? 100, 40)
            XCTAssertFalse(strap.isVibrating)
            XCTAssertFalse(strap.player.owesStop)
        }
    }

    func testNoCallStartsRightBeforeTheQuietMinute() {
        var strap = Stand(SmartWakePattern.steady.call, quietAt: 9)
        strap.begin()
        XCTAssertEqual(strap.results, [StrapCallResult(end: .stopped)])
        XCTAssertTrue(strap.sent.isEmpty)
        XCTAssertTrue(strap.player.isOver)
    }

    /// Not even a stop goes out then: nobody knows whether it would silence the strap's own alarm.
    func testNothingGoesOutInTheQuietMinuteNotEvenAStop() {
        var strap = Stand(SmartWakePattern.steady.call, quietAt: 20)
        strap.loginsWork = false
        strap.loginTakes = 60
        strap.begin()
        strap.run(to: 9)
        strap.understands = false
        strap.run(to: 200)
        XCTAssertEqual(strap.results.first?.end, .stopped)
        XCTAssertLessThan(strap.sent.last?.at ?? 100, 20)
        XCTAssertTrue(strap.player.isOver)
        XCTAssertTrue(strap.player.owesStop, "for after the quiet minute")
    }
}
