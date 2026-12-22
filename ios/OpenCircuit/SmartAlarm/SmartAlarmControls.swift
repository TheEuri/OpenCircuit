import OpenCircuitKit
import SwiftUI
import ZeppKit

// What the person can do with a saved alarm, below what it is going to do.

/// The alarm's switch. Turning a repeating alarm off asks first: a day off is the usual reason to touch it, and an
/// alarm nobody turned back on is missed the day after.
struct SmartAlarmSwitch: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let now: Date

    @State private var isAsking = false

    var body: some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Alarm")
                Text(SmartAlarmControls.days(snapshot.settings.weekdays))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Turn off the alarm?", isPresented: $isAsking, titleVisibility: .visible) {
            if let skip { Button(skip.title, action: actions.skipNext) }
            Button("Turn off") { turn(on: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let skip { Text(skip.consequence) }
        }
    }

    private var skip: SmartAlarmSkip? { SmartAlarmSkip(snapshot, at: now) }

    /// While the question is open the switch stays where the finger left it.
    private var isOn: Binding<Bool> {
        Binding(get: { snapshot.settings.isOn && !isAsking }, set: { on in
            if on || snapshot.settings.weekdays.isEmpty { turn(on: on) } else { isAsking = true }
        })
    }

    private func turn(on: Bool) {
        var settings = snapshot.settings
        settings.isOn = on
        actions.save(settings)
    }
}

/// The way to a free morning that keeps the alarm.
struct SmartAlarmSkip: Equatable {
    let title: String
    let consequence: String

    /// nil when a morning is skipped already: there is room for one, so skipping another would bring that one back.
    init?(_ snapshot: SmartAlarmSnapshot, at now: Date, calendar: Calendar = .current) {
        guard snapshot.skipped == nil, let next = snapshot.next?.deadline,
              let after = snapshot.settings.skipped(next).nextOccurrence(after: now, calendar: calendar)?.deadline
        else { return nil }
        switch SmartAlarmControls.days(from: now, to: next, calendar) {
        case 0: title = String(localized: "Skip only today")
        case 1: title = String(localized: "Skip only tomorrow")
        default: title = String(localized: "Skip only \(SmartAlarmStory.weekday(next))")
        }
        // From a week on, a weekday alone would be taken for this week's.
        let day = SmartAlarmControls.days(from: now, to: after, calendar) < 7
            ? SmartAlarmStory.weekday(after) : after.formatted(.dateTime.weekday(.wide).day().month(.wide))
        consequence = String(localized: "If you skip, the next one is \(day).")
    }
}

/// "Test", and when that was last done.
struct SmartAlarmTestRow: View {
    let tested: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    title
                    Spacer(minLength: 0)
                    note
                }
                VStack(alignment: .leading, spacing: 2) {
                    title
                    note
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View { Text("Test").foregroundStyle(Theme.accent) }
    private var note: some View { Text(tested).font(.subheadline).foregroundStyle(Color.secondary) }
}

/// A row that leads somewhere. One of the alarm's opens a page and the next one a sheet: they look the same.
struct SmartAlarmLinkRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 0)
                KeylineGlyph(.chevronRight, size: 12, relativeTo: .caption).foregroundStyle(.tertiary)
            }
            .foregroundStyle(Color.primary)
        }
    }
}

enum SmartAlarmControls {
    /// "Weekdays", in the words of the strap's own list of alarms.
    @MainActor
    static func days(_ weekdays: Set<Int>) -> String {
        var days: ZeppAlarmDays = .once
        // The strap's week begins on Monday, `Calendar`'s on Sunday.
        for weekday in weekdays { days.insert(ZeppAlarmDays(rawValue: UInt8(1) << UInt8((weekday + 5) % 7))) }
        return HelioAlarmsView.daysText(days)
    }

    static func tested(_ last: Date?, at now: Date, calendar: Calendar = .current) -> String {
        guard let last else { return String(localized: "Not tested yet") }
        switch days(from: last, to: now, calendar) {
        case ...0: return String(localized: "Tested today")
        case 1: return String(localized: "Tested yesterday")
        default: return String(localized: "Tested on \(last.formatted(.dateTime.day().month()))")
        }
    }

    /// Midnights between the two.
    static func days(from start: Date, to end: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
    }
}
