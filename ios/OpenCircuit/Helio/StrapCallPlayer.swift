import Foundation
import OpenCircuitKit

/// One call of the smart wake alarm on the strap's motor, as a pure state machine with injected time: what
/// goes out on `0x001A` and when (ZEPP_PROTOCOL.md §11.3, §11.4), and when a new login has to come first.
/// `HelioSession` sends what it answers and tells it what the strap said.
///
/// - Every pulse is a start `03` and a stop `06`, each at its own time counted from the start of the call.
///   Nothing waits for an answer, so a late one never bends the rhythm.
/// - `04` answers a start but carries no number, so answers are counted per run (`SmartWakePattern.runLength`)
///   and not matched to pulses. A whole run without one means the strap no longer understands this app: log in
///   again, and go on with the next run, also when that login didn't work. The answers may be all that is
///   missing. Once the call's logins are used up, the next run without an answer ends it.
/// - One `03` vibrates until a `06`. A stop the strap may not have understood stays owed (`owesStop`) until it
///   answers the `01` sent right after it.
struct StrapCallPlayer {

    enum Command: Equatable {
        /// `03`.
        case startMotor
        /// `06`.
        case stopMotor
        /// `01`: harmless, and only answered to a login that is alive.
        case ask
        /// Log in again and have it proved. The outcome comes back through `loggedIn(_:now:)`. Always the last
        /// command of its output.
        case logIn
    }

    struct Output: Equatable {
        var commands: [Command] = []
        /// The strap has just confirmed its first start.
        var firstAnswer: Date?
        /// How the call went, once. The machine may still be proving its last stop after this (`isOver`).
        var result: StrapCallResult?
    }

    /// How long the strap has to answer the `01` after a stop.
    static let proofTimeout: TimeInterval = 3
    static let loginsPerCall = 3
    /// Another app's login is let through first: two at once spoil each other.
    static let otherLoginPause: TimeInterval = 1
    /// Left before the quiet minute to prove the last stop, a new login included.
    static let closeBeforeQuiet: TimeInterval = 10
    /// A pulse with less than this left isn't started late.
    static let shortestPulse: TimeInterval = 0.25
    /// A `07` this soon after a stop of ours may be the answer to it.
    static let stopEchoWindow: TimeInterval = 2

    private enum Stage: Equatable {
        case idle
        /// A new login comes before the first pulse.
        case opening
        case playing(from: Date)
        /// The caller has its result; the last stop is being proved. nil: waiting for a login.
        case closing(until: Date?)
        case over
    }

    private let pulses: [SmartWakePulse]
    /// When each run ends, in seconds from the start of the call.
    private let runEnds: [TimeInterval]
    /// When the quiet minute around the strap's own alarm begins: nothing goes out from then on.
    private let quietAt: Date?

    private var stage = Stage.idle
    private(set) var result = StrapCallResult()
    /// A start went out, and the strap hasn't shown since that it understood a stop: the motor may be running.
    private(set) var owesStop: Bool
    private(set) var isLoggingIn = false

    /// The next pulse to start, and the one that is on.
    private var next = 0
    private var playing: Int?
    /// The run going on, or the one that comes next during a pause.
    private var run = 0
    private var sentInRun = false
    private var answeredInRun = false

    private var needsLogin = false
    private var loginAllowedAt = Date.distantPast
    /// The run that has had its login; -1 is the time before the first pulse.
    private var lastLoginRun: Int?
    private var closingLoginUsed = false

    /// Our stops that a `07` may still answer, and how many in a row went without one.
    private var openStops: [Date] = []
    private var unechoedStops = 0

    /// - Parameters:
    ///   - quietAt: the start of the quiet minute, when there is one ahead.
    ///   - owesStop: the call before this one never proved its last stop.
    init(_ pulses: [SmartWakePulse], quietAt: Date? = nil, owesStop: Bool = false) {
        let pulses = pulses.filter { $0.length > 0 }.sorted { $0.start < $1.start }
        var ends = [TimeInterval]()
        var runStart = -TimeInterval.infinity
        for pulse in pulses {
            if pulse.start >= runStart + SmartWakePattern.runLength {
                runStart = pulse.start
                ends.append(pulse.end)
            } else {
                ends[ends.count - 1] = max(ends[ends.count - 1], pulse.end)
            }
        }
        self.pulses = pulses
        runEnds = ends
        self.quietAt = quietAt
        self.owesStop = owesStop
    }

    var isOver: Bool { stage == .over }

    /// The pattern (or the login before it) is still going; false once the result is out.
    var isPlaying: Bool {
        switch stage {
        case .opening, .playing: return true
        case .idle, .closing, .over: return false
        }
    }

    /// When `tick(now:)` next has something to do. nil while a login's outcome is all it waits for.
    var nextDeadline: Date? {
        var dates = [Date]()
        switch stage {
        case .idle, .over:
            return nil
        case .opening:
            break
        case .playing(let start) where !isLoggingIn:
            if let playing {
                dates.append(start.addingTimeInterval(pulses[playing].end))
            } else if next < pulses.count {
                dates.append(start.addingTimeInterval(pulses[next].start))
            }
            if run < runEnds.count { dates.append(start.addingTimeInterval(runEnds[run])) }
            if mayLogIn { dates.append(loginAllowedAt) }
        case .playing:
            break
        case .closing(let until):
            if let until { dates.append(until) }
        }
        if let quietAt { dates.append(isPlaying ? quietAt.addingTimeInterval(-Self.closeBeforeQuiet) : quietAt) }
        return dates.min()
    }

    // MARK: Inputs

    /// Starts the call. When the login is known to be dead a new one comes first, and the pattern begins once
    /// that is settled: the person feels all of it.
    mutating func begin(now: Date, loginIsDead: Bool) -> Output {
        var out = Output()
        guard stage == .idle else { return out }
        guard !pulses.isEmpty else {
            end(.finished, now: now, &out)
            return out
        }
        if let quietAt, now >= quietAt.addingTimeInterval(-Self.closeBeforeQuiet) {
            stage = .over
            result.end = .stopped
            out.result = result
            return out
        }
        needsLogin = loginIsDead
        if loginIsDead {
            stage = .opening
            lastLoginRun = -1
            logIn(&out)
        } else {
            open(now, &out)
        }
        return out
    }

    /// Call at (or after) `nextDeadline`.
    mutating func tick(now: Date) -> Output {
        var out = Output()
        guard stage != .idle, stage != .over else { return out }
        if let quietAt, now >= quietAt {
            // Not even a stop goes out any more: what is owed is sent after the quiet minute.
            if isPlaying {
                result.end = .stopped
                out.result = result
            }
            stage = .over
            isLoggingIn = false
            return out
        }
        if let quietAt, isPlaying, now >= quietAt.addingTimeInterval(-Self.closeBeforeQuiet) {
            end(.stopped, now: now, &out)
            return out
        }
        switch stage {
        case .playing: play(now, &out)
        case .closing: goOnClosing(now, &out)
        case .idle, .opening, .over: break
        }
        return out
    }

    /// `04` with a valid checksum: the strap took a start.
    mutating func answered(now: Date) -> Output {
        var out = Output()
        guard case .playing = stage, result.answered < result.sent else { return out }
        result.answered += 1
        answeredInRun = true
        needsLogin = false
        if result.answered == 1 { out.firstAnswer = now }
        return out
    }

    /// The answer to `01`, with a valid checksum: the login is alive, and a stop sent before the question was
    /// understood.
    mutating func proved(now: Date) -> Output {
        let out = Output()
        needsLogin = false
        if case .closing(until: _?) = stage {
            owesStop = false
            stage = .over
        }
        return out
    }

    /// `07`: the strap stopped by itself.
    // SPEC-GAP: §11.3 doesn't say whether the strap also answers our own `06` with a `07`. One that comes within
    // 2 s of a stop of ours is taken for that, until two stops in a row went without: then it isn't something this
    // strap does, and any `07` is its own. Every login starts that count over (`loggedIn`).
    mutating func strapStopped(now: Date) -> Output {
        var out = Output()
        guard case .playing = stage else { return out }
        openStops.removeAll { now.timeIntervalSince($0) > Self.stopEchoWindow }
        if unechoedStops < 2, !openStops.isEmpty {
            openStops.removeFirst()
            unechoedStops = 0
            return out
        }
        end(.stoppedOnStrap, now: now, &out)
        return out
    }

    /// Another app is logging in on the strap: from here on it understands that app and not this one.
    mutating func otherLogin(now: Date) -> Output {
        let out = Output()
        guard !isLoggingIn, stage != .idle, stage != .over else { return out }
        needsLogin = true
        loginAllowedAt = now.addingTimeInterval(Self.otherLoginPause)
        // The question after the last stop won't be answered now: don't wait for it.
        if case .closing(let until?) = stage { stage = .closing(until: min(until, loginAllowedAt)) }
        return out
    }

    /// The login asked for is over. `proved`: the strap answered under it.
    mutating func loggedIn(_ proved: Bool, now: Date) -> Output {
        var out = Output()
        guard isLoggingIn else { return out }
        isLoggingIn = false
        needsLogin = !proved
        // The strap couldn't read the stops that went out before. That it left them unanswered says nothing about it.
        openStops = []
        unechoedStops = 0
        switch stage {
        case .idle, .over:
            break
        case .opening:
            open(now, &out)
        case .playing:
            // Whatever ran before the login is stopped first: the stop that belonged to it may never have been
            // understood. A pulse still due is then taken up again.
            if owesStop { stopMotor(now, &out, pulse: false) }
            if let playing { next = playing }
            playing = nil
            play(now, &out)
        case .closing:
            guard proved else {
                stage = .over
                return out
            }
            stopMotor(now, &out)
            askWhetherItStopped(now, &out)
        }
        return out
    }

    /// Ends the call now.
    mutating func stop(now: Date) -> Output {
        var out = Output()
        if isPlaying { end(.stopped, now: now, &out) }
        return out
    }

    /// The link dropped. `owesStop` says whether the next connection has a stop to send (§11.4).
    mutating func linkLost() -> Output {
        var out = Output()
        if isPlaying {
            result.end = .linkLost
            out.result = result
        }
        stage = .over
        isLoggingIn = false
        return out
    }

    // MARK: The pattern

    private mutating func open(_ now: Date, _ out: inout Output) {
        stage = .playing(from: now)
        if owesStop { stopMotor(now, &out) }
        play(now, &out)
    }

    /// Everything the pattern has due at `now`.
    private mutating func play(_ now: Date, _ out: inout Output) {
        guard case .playing(let start) = stage, !isLoggingIn else { return }
        if let playing, now >= start.addingTimeInterval(pulses[playing].end) { stopMotor(now, &out) }
        var isGivenUp = false
        while run < runEnds.count, now >= start.addingTimeInterval(runEnds[run]) {
            if sentInRun, !answeredInRun {
                needsLogin = true
                isGivenUp = result.logins >= Self.loginsPerCall
            }
            sentInRun = false
            answeredInRun = false
            run += 1
        }
        guard run < runEnds.count else {
            return end(result.answered > 0 ? .finished : .noAnswer, now: now, &out)
        }
        guard !isGivenUp else { return end(.noAnswer, now: now, &out) }
        if mayLogIn, now >= loginAllowedAt {
            lastLoginRun = run
            return logIn(&out)
        }
        while next < pulses.count, now >= start.addingTimeInterval(Self.lastStart(of: pulses[next])) { next += 1 }
        if playing == nil, next < pulses.count, now >= start.addingTimeInterval(pulses[next].start) {
            playing = next
            next += 1
            sentInRun = true
            owesStop = true
            result.sent += 1
            out.commands.append(.startMotor)
        }
    }

    /// One login per run, three per call.
    private var mayLogIn: Bool { needsLogin && lastLoginRun != run && result.logins < Self.loginsPerCall }

    /// After this a late start of `pulse` isn't worth it.
    private static func lastStart(of pulse: SmartWakePulse) -> TimeInterval {
        pulse.end - min(shortestPulse, pulse.length / 2)
    }

    /// `pulse`: the pulse that is on ends with it.
    private mutating func stopMotor(_ now: Date, _ out: inout Output, pulse: Bool = true) {
        if pulse { playing = nil }
        if !openStops.isEmpty { unechoedStops += 1 }
        openStops.removeAll { now.timeIntervalSince($0) > Self.stopEchoWindow }
        openStops.append(now)
        out.commands.append(.stopMotor)
    }

    private mutating func logIn(_ out: inout Output) {
        isLoggingIn = true
        result.logins += 1
        out.commands.append(.logIn)
    }

    // MARK: The end

    /// Tells the caller, then sees to it that the motor is off.
    private mutating func end(_ end: StrapCallResult.End, now: Date, _ out: inout Output) {
        result.end = end
        out.result = result
        guard owesStop else {
            stage = .over
            return
        }
        if playing != nil { stopMotor(now, &out) }
        if isLoggingIn {
            closingLoginUsed = true
            stage = .closing(until: nil)
        } else if needsLogin {
            stage = .closing(until: max(now, loginAllowedAt))
            goOnClosing(now, &out)
        } else {
            askWhetherItStopped(now, &out)
        }
    }

    private mutating func askWhetherItStopped(_ now: Date, _ out: inout Output) {
        out.commands.append(.ask)
        stage = .closing(until: now.addingTimeInterval(Self.proofTimeout))
    }

    /// The last stop wasn't proved in time. One login more than the call's own three is allowed for it: a motor
    /// left running is worse than one login too many.
    private mutating func goOnClosing(_ now: Date, _ out: inout Output) {
        guard case .closing(let until?) = stage, now >= until else { return }
        guard !closingLoginUsed else {
            stage = .over
            return
        }
        closingLoginUsed = true
        stage = .closing(until: nil)
        logIn(&out)
    }
}
