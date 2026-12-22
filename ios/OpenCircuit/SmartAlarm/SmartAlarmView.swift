import OpenCircuitKit
import SwiftUI

/// The alarm's page, with the real alarm. It answers one question: is the next morning covered?
struct SmartAlarmView: View {
    var body: some View {
        SmartAlarmLive { SmartAlarmScreen(snapshot: $0, actions: $1, moment: $2) }
    }
}

/// The page itself, from plain values: the demo screens and the tests bring their own.
struct SmartAlarmScreen: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let moment: SmartAlarmMoment

    var body: some View {
        EmptyView()
    }
}
