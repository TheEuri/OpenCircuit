#if DEBUG && targetEnvironment(simulator)
import SwiftUI

extension SmartAlarmDemo {
    /// The alarm's sheets, `smart-alarm-edit` and so on.
    @MainActor
    static func sheet(_ id: String) -> AnyView? { nil }
}
#endif
