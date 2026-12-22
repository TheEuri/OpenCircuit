import Foundation

/// What the strap's connection is doing, in plain language (decision 7's key states included).
/// One mapping for the Today card, the setup screen and the device screen, so they never disagree.
struct HelioStatus: Equatable {
    enum Tone: Equatable { case neutral, working, good, attention }

    /// The key states of decision 7, plus the connection's.
    enum Kind: Equatable {
        case bluetoothOff, bluetoothDenied
        case notSetUp, keyNeeded
        case searching, notFound, connecting, authenticating, settingUp
        case keyRejected, strapBusy, unsupported
        case syncing, ready, disconnected
    }

    let kind: Kind
    let title: String
    let detail: String?
    let tone: Tone

    /// Link to the key guide (docs/HELIO_KEY_EXTRACTION.md), for the key states.
    static let keyGuideURL = URL(string: "https://github.com/perezjuanj/OpenCircuit/blob/master/docs/HELIO_KEY_EXTRACTION.md")!

    /// Where the key comes from (`docs/HELIO_KEY_EXTRACTION.md`: Zepp's servers create it at pairing;
    /// OpenCircuit reads it from an email-and-password Zepp account). The in-app sign-in is the only way
    /// shown here; the computer route lives in the setup screen's Troubleshooting section. One constant
    /// for the setup screen's "Before you start" and onboarding's first steps, so the two can't fork
    /// (review-256 F1, F9).
    static let keyOriginCopy = String(localized: "The strap talks only to an app that knows its 16-byte key. Zepp's servers create the key once, when you pair the strap in the Zepp app. OpenCircuit gets it for you when you sign in once to your Zepp account with its email and password. Syncing never signs in to Zepp.")

    /// Decision 6's coexistence copy, verbatim.
    static let dontUnpairCopy = String(localized: "Don't unpair the strap in the Zepp app; unpairing makes the key stop working.")
    /// The direct instruction while the strap can't be reached (strap busy / not found / searching). Zepp shares
    /// this phone's link to the strap and is never asked to go: OpenCircuit tries again by itself (smart wake alarm).
    static let zeppBluetoothCopy = String(localized: "Zepp can stay open. If the strap doesn't answer, wait a minute and try again.")

    /// Setup and onboarding copy: Zepp can stay, and what to do if the strap still reads as busy. The status lines
    /// keep `zeppBluetoothCopy` as the direct instruction.
    static let zeppCoexistCopy = String(localized: "Zepp can stay installed and open: both apps share the strap's connection. If OpenCircuit ever says the strap is busy, wait a minute and try again. Start workouts in OpenCircuit (Activity tab ▸ Workout).")

    /// The strap goes on refusing a key it accepted before (`HelioSession.LoginTrouble.refused`).
    static let keepsRefusingCopy = String(localized: "The strap keeps refusing the saved key. OpenCircuit goes on trying. If you unpaired the strap in Zepp or reset it, get the key again and replace it.")

    /// - Parameters:
    ///   - connection: `HelioConnection.state`.
    ///   - phase: the live session's phase, nil without a session.
    ///   - hasKey / keyRejected: from the key store.
    ///   - hasSavedStrap: a strap was connected on this phone before.
    ///   - loginTrouble: the session's (smart wake alarm). Every screen has to pass it: the phase goes on saying
    ///     `.authenticating`, for hours if need be.
    static func from(connection: HelioConnection.State, phase: HelioSession.Phase?, hasKey: Bool,
                     keyRejected: Bool, hasSavedStrap: Bool, endedBusy: Bool = false,
                     loginTrouble: HelioSession.LoginTrouble? = nil) -> HelioStatus {
        switch connection {
        case .bluetoothOff:
            return .init(kind: .bluetoothOff, title: String(localized: "Bluetooth is off"),
                         detail: String(localized: "Turn Bluetooth on to reach the strap."), tone: .attention)
        case .bluetoothDenied:
            return .init(kind: .bluetoothDenied, title: String(localized: "Bluetooth not allowed"),
                         detail: String(localized: "Allow OpenCircuit in Settings ▸ Privacy & Security ▸ Bluetooth."), tone: .attention)
        case .searching:
            return .init(kind: .searching, title: String(localized: "Looking for the strap…"),
                         detail: String(localized: "Keep it close to the phone. ") + zeppBluetoothCopy, tone: .working)
        case .notFound:
            return .init(kind: .notFound, title: String(localized: "No Helio Strap found"),
                         detail: String(localized: "Make sure it's charged and nearby. ") + zeppBluetoothCopy, tone: .attention)
        case .connecting:
            return .init(kind: .connecting, title: String(localized: "Connecting…"),
                         detail: String(localized: "The phone reconnects whenever the strap is in range."), tone: .working)
        case .idle:
            if !hasSavedStrap && !hasKey {
                return .init(kind: .notSetUp, title: String(localized: "Not set up"), detail: String(localized: "Add the strap's key to connect."), tone: .neutral)
            }
            if keyRejected { return rejected }
            if !hasKey { return keyNeeded }
            if endedBusy { return busy }
            return .init(kind: .disconnected, title: String(localized: "Not connected"), detail: nil, tone: .neutral)
        case .connected:
            break
        }
        switch phase {
        case nil, .starting?:
            return .init(kind: .connecting, title: String(localized: "Connecting…"), detail: nil, tone: .working)
        case .keyless?:
            return keyNeeded
        case .keyRejected?:
            return rejected
        case .authenticating?:
            if let loginTrouble { return goesOnTrying(loginTrouble) }   // smart wake alarm
            return .init(kind: .authenticating, title: String(localized: "Checking the key…"), detail: nil, tone: .working)
        case .strapBusy?:
            return busy
        case .unsupported?:
            return .init(kind: .unsupported, title: String(localized: "Not supported"),
                         detail: String(localized: "This device doesn't offer what OpenCircuit needs."), tone: .attention)
        case .settingUp?:
            return .init(kind: .settingUp, title: String(localized: "Connected, getting ready…"), detail: nil, tone: .working)
        case .syncing?:
            return .init(kind: .syncing, title: String(localized: "Syncing history…"), detail: nil, tone: .working)
        case .ready?:
            return .init(kind: .ready, title: String(localized: "Connected"), detail: nil, tone: .good)
        }
    }

    /// The logins go on failing and the app goes on trying: what is wrong matters more than that it is busy with it.
    private static func goesOnTrying(_ trouble: HelioSession.LoginTrouble) -> HelioStatus {
        switch trouble {
        case .refused: return .init(kind: .keyRejected, title: rejected.title, detail: keepsRefusingCopy, tone: .attention)
        case .unanswered: return busy
        }
    }

    static let busy = HelioStatus(
        kind: .strapBusy, title: String(localized: "Strap busy"),
        detail: String(localized: "Another phone or app seems to hold the strap. ") + zeppBluetoothCopy, tone: .attention)

    static let keyNeeded = HelioStatus(
        kind: .keyNeeded, title: String(localized: "Key needed"),
        detail: String(localized: "Without the key the strap shares only live heart rate, and only if its Heart Rate Broadcast setting is on in the Zepp app."),
        tone: .attention)

    static let rejected = HelioStatus(
        kind: .keyRejected, title: String(localized: "Key rejected"),
        detail: String(localized: "The strap refused the saved key. It stops working after the strap is unpaired in Zepp or reset. Get the key again and replace it."),
        tone: .attention)
}
