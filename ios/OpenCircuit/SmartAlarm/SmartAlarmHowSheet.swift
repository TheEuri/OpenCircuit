import OpenCircuitKit
import SwiftUI

/// The rule, what to expect of it, what helps, what it doesn't do, and where that comes from.
struct SmartAlarmHowSheet: View {
    let settings: SmartWakeSettings

    @Environment(\.dismiss) private var dismiss

    /// The rule's own numbers. Those inside a sentence are checked against it by a test.
    static let rule = WakeMomentDetector.Parameters()

    var body: some View {
        NavigationStack {
            List {
                Section { facts } header: { Text("What it looks at") }
                Section { paragraphs(expectations) } header: { Text("What to expect") }
                Section { paragraphs(advice) } header: { Text("What helps") }
                Section { paragraphs(limits) } header: { Text("What it won't do") }
                Section { sources } header: { Text("Sources") }
            }
            .navigationTitle("How it works")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .tint(Theme.accent)
    }

    // MARK: What it looks at

    private var occurrence: SmartWakeOccurrence {
        SmartWakeOccurrence(deadline: SmartAlarmDraft.date(of: settings.minuteOfDay), windowMinutes: settings.windowMinutes)
    }

    @ViewBuilder
    private var facts: some View {
        SmartAlarmFact(title: String(localized: "Heart rate"), value: String(localized: "every second"),
                       note: String(localized: "Compares the last 10 seconds with the 5 minutes before."))
        SmartAlarmFact(title: String(localized: "Jump that counts"), value: Self.jump,
                       note: String(localized: "It depends on how much your heart rate varies that night."))
        if occurrence.windowMinutes > 0 {
            SmartAlarmFact(title: String(localized: "When it can vibrate early"), value: window,
                           note: String(localized: "Once a morning, for less than a minute. Never in the 20 minutes after you save the alarm."))
        } else {
            SmartAlarmFact(title: String(localized: "When it can vibrate early"), value: String(localized: "Never"),
                           note: String(localized: "As you chose."))
        }
        SmartAlarmFact(title: String(localized: "Set time"), value: SmartAlarmNotice.clock(occurrence.deadline),
                       note: String(localized: "Also after an early vibration. The strap vibrates for up to a minute."))
    }

    static var jump: String {
        let least = String(Int(rule.smallestJump)), most = String(Int(rule.largestJump))
        return String(localized: "\(least) to \(most) bpm")
    }

    private var window: String {
        "\(SmartAlarmNotice.clock(occurrence.windowStart)) – \(SmartAlarmNotice.clock(occurrence.lastCall))"
    }

    // MARK: In words

    private var expectations: [String] {
        let cost = SmartAlarmDraft.cost(windowMinutes: settings.windowMinutes, at: SmartAlarmNotice.clock(occurrence.deadline))
        guard settings.windowMinutes > 0 else { return [cost] }
        return [cost, String(localized: "About half of those times it would have found the person awake or nearly so. The other times, asleep. No study has shown that waking up like this makes the morning better.")]
    }

    private var advice: [String] {
        [String(localized: "Keep the iPhone nearby with Bluetooth on, and don't swipe OpenCircuit closed."),
         String(localized: "In Sleep Focus, allow OpenCircuit's notifications. Otherwise the “I'm up” button doesn't show on the Lock Screen."),
         String(localized: "In AltStore, turn on Background Refresh. Without a refresh, OpenCircuit stops opening after 7 days."),
         String(localized: "If iOS installs an update during the night, the app can't follow until you unlock the iPhone."),
         String(localized: "On a morning you can't miss, set an alarm in the Clock app too. Alarms of other apps were reported to go off late on iPhones that nobody had touched for hours.")]
    }

    private var limits: [String] {
        [String(localized: "It doesn't know your sleep stage: stages are worked out after the night ends. It doesn't use movement either.")]
    }

    private func paragraphs(_ texts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(texts, id: \.self) { Text($0).font(.footnote).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.vertical, 2)
    }

    private var sources: some View {
        ForEach(HealthSources.source(.smartAlarm).citations, id: \.self) { citation in
            Link(destination: citation.url) {
                Label {
                    Text(citation.text).font(.footnote).multilineTextAlignment(.leading)
                } icon: {
                    Image(systemName: "book.closed")
                }
            }
            .accessibilityHint("Opens the source in Safari")
        }
    }
}
