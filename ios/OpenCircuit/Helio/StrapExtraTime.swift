import UIKit

/// Extra time from iOS (`UIApplication.beginBackgroundTask`) for the moments of the smart wake alarm that
/// can't wait for the strap to wake the app: a silent stream, a call, a login. iOS gives one allowance of
/// about 30 s to the whole app, so one assertion serves every reason that stands.
@MainActor
final class StrapExtraTime {
    enum Reason: Hashable { case silence, call, login }

    /// `UIApplication`'s two calls, so tests can count them and end one early.
    struct Source {
        /// The token, or nil when iOS gives none. `expired` runs just before iOS suspends the app.
        var begin: @MainActor (_ expired: @escaping @MainActor () -> Void) -> Int?
        var end: @MainActor (Int) -> Void

        /// Nothing is asked for (tests that don't look at it).
        static let none = Source(begin: { _ in nil }, end: { _ in })
        static let live = Source(
            begin: { expired in
                let task = UIApplication.shared.beginBackgroundTask(withName: "helio smart wake") {
                    MainActor.assumeIsolated { expired() }
                }
                return task == .invalid ? nil : task.rawValue
            },
            end: { UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: $0)) })
    }

    private let source: Source
    private var token: Int?
    /// What stands, and who wants to know when iOS ends the time.
    private var reasons: [Reason: @MainActor () -> Void] = [:]

    init(_ source: Source) { self.source = source }

    /// Holds the time for `reason`. A reason that outlives it isn't given more; a new one asks again.
    /// false when there is none.
    @discardableResult
    func hold(_ reason: Reason, expired: @escaping @MainActor () -> Void = {}) -> Bool {
        guard reasons[reason] == nil else { return token != nil }
        reasons[reason] = expired
        if token == nil { token = source.begin { [weak self] in self?.timeIsUp() } }
        return token != nil
    }

    func letGo(_ reason: Reason) {
        reasons[reason] = nil
        guard reasons.isEmpty, let token else { return }
        self.token = nil
        source.end(token)
    }

    func letGoOfAll() {
        for reason in Array(reasons.keys) { letGo(reason) }
    }

    private func timeIsUp() {
        guard let token else { return }
        // Ended first: iOS terminates an app that keeps a task past its expiry.
        self.token = nil
        source.end(token)
        for expired in Array(reasons.values) { expired() }
    }
}
