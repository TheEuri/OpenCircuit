import AVFoundation
import Foundation
import OpenCircuitKit

/// Keeps iOS from suspending the app during the night.
@MainActor
protocol SmartAlarmKeepingAwake: AnyObject {
    var isOn: Bool { get }
    /// Times it had to be started again, for the night's record.
    var restarts: Int { get }
    func start()
    /// Starts it again when something stopped it. Cheap, so call it often.
    func check()
    func stop()
}

/// Plays silence from the start of the night until the iPhone's alarm has gone off, and never outside it.
///
/// The strap's heart rate alone can't be trusted to do this: it arrives only while the app asks for it every
/// second, so one silence of about ten seconds would end the night for good. The two cover for each other: a
/// reading can start the silence again after a phone call, and the silence keeps the recovery running when the
/// readings stop. It also keeps the iPhone from idling, which is when iOS's own alarms were reported late.
///
/// It mixes with other sound, so music or a podcast goes on playing.
@MainActor
final class SmartAlarmSilence: SmartAlarmKeepingAwake {
    private(set) var isOn = false
    private(set) var restarts = 0
    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    /// After a refusal (a phone call, for one) it waits a little before it tries again.
    private var notBefore = Date.distantPast
    private static let pauseAfterRefusal: TimeInterval = 10

    func start() {
        guard !isOn else { return check() }
        isOn = true
        restarts = 0
        notBefore = .distantPast
        observe()
        play()
    }

    func check() {
        guard isOn, player?.isPlaying != true, Date() >= notBefore else { return }
        restarts += 1
        play()
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func play() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            if player == nil {
                player = try AVAudioPlayer(data: Self.silence)
                player?.numberOfLoops = -1
            }
            if player?.play() != true { refused("not playing") }
        } catch {
            refused(error.localizedDescription)
        }
    }

    private func refused(_ reason: String) {
        player = nil
        notBefore = Date().addingTimeInterval(Self.pauseAfterRefusal)
        smartAlarmLog.error("silence didn't start: \(reason, privacy: .public)")
    }

    private func playAgain() {
        notBefore = .distantPast
        check()
    }

    private func observe() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                guard type == .ended else { return }
                MainActor.assumeIsolated { self?.playAgain() }
            },
            // The audio system started over: the old player is dead.
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.player = nil
                    self?.playAgain()
                }
            },
        ]
    }

    /// Thirty seconds of nothing: a WAV file, 8 kHz, 16 bit, one channel.
    static let silence: Data = {
        let rate: UInt32 = 8000, bytes: UInt32 = rate * 2 * 30
        var wav = Data()
        func add(_ text: String) { wav.append(contentsOf: text.utf8) }
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        add("RIFF"); add(36 + bytes); add("WAVE")
        add("fmt "); add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(rate); add(rate * 2); add(UInt16(2)); add(UInt16(16))
        add("data"); add(bytes)
        wav.append(Data(count: Int(bytes)))
        return wav
    }()
}
