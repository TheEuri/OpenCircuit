import Foundation
import UIKit

// What the strap's connection tells the smart wake alarm (`SmartAlarmStrapListener`), and the clock changes it
// passes on to the strap. The session's own part is `HelioSession+SmartAlarm.swift`.

/// What the alarm has been told so far.
struct StrapAlarmNews {
    /// "The strap spoke" at most this often: it is only a chance to start the night.
    static let spokeEvery: TimeInterval = 60

    /// The session there is now was announced as ready.
    var isAnnounced = false
    private var spokeAt: Date?

    mutating func mayTellItSpoke(now: Date) -> Bool {
        if let spokeAt, now >= spokeAt, now.timeIntervalSince(spokeAt) < Self.spokeEvery { return false }
        spokeAt = now
        return true
    }
}

extension HelioConnection {
    /// The connection that made a session last, known without creating one.
    private static weak var current: HelioConnection?

    /// Who hears about the strap for the smart wake alarm. Static and weak, like `wakeHandler`: setting it never
    /// creates the connection for someone with a ring. A strap that is ready already is told at once.
    static weak var smartAlarmListener: (any SmartAlarmStrapListener)? {
        didSet {
            guard smartAlarmListener != nil, let connection = current, let session = connection.session,
                  session.ready else { return }
            connection.tellAlarmStrapIsReady(session)
        }
    }

    /// A session of this connection, before it starts.
    func prepareForSmartAlarm(_ session: HelioSession) {
        Self.current = self
        session.onReady = { [weak self, weak session] in
            guard let self, let session, session === self.session else { return }
            self.tellAlarmStrapIsReady(session)
        }
    }

    private func tellAlarmStrapIsReady(_ session: HelioSession) {
        alarmNews.isAnnounced = true
        Self.smartAlarmListener?.strapIsReady(session)
    }

    /// The session is gone: the link dropped, or the app let go of it.
    func tellAlarmStrapIsGone() {
        guard alarmNews.isAnnounced else { return }
        alarmNews.isAnnounced = false
        Self.smartAlarmListener?.strapIsGone()
    }

    /// Something arrived that nobody here asked for. During the night's stream that is no news.
    func tellAlarmStrapSpoke(now: Date = Date()) {
        guard session?.liveHeartRateOwner != .smartWake, alarmNews.mayTellItSpoke(now: now) else { return }
        Self.smartAlarmListener?.strapSpoke()
    }

    /// The strap's alarms go by the clock it was last given, and a link that is held for days brings no new setup
    /// to set it. iOS reports a new time zone, and daylight saving time as a significant change.
    func observeClockChanges() {
        let changes: [Notification.Name] = [.NSSystemTimeZoneDidChange, UIApplication.significantTimeChangeNotification]
        clockObservers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session?.sendClockAgain() }
            }
        }
    }
}
