import OpenCircuitKit
import SwiftUI

/// Time, days, how early, and whether the iPhone goes off too. Nothing is written before Save, so the strap is
/// written to once.
struct SmartAlarmEditSheet: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let now: Date

    var body: some View {
        EmptyView()
    }
}
