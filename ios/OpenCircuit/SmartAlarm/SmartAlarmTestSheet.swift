import OpenCircuitKit
import SwiftUI

/// Three minutes that show whether the alarm wakes this person: the strap, then the iPhone, then two questions.
/// It follows `snapshot.rehearsal`, so it can be closed and opened again at any point.
struct SmartAlarmTestSheet: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let now: Date

    var body: some View {
        EmptyView()
    }
}
