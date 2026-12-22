import OpenCircuitKit
import SwiftUI

/// What happened on the last mornings, counted and one by one. No averages of anything else, no score.
struct SmartAlarmMorningsView: View {
    /// Newest first.
    let mornings: [SmartWakeMorning]
    /// The records of the last nights that are still kept, to share.
    let files: () -> [URL]
    let now: Date

    var body: some View {
        EmptyView()
    }
}
