import OpenCircuitKit
import SwiftUI

/// Time, days, how early, and whether the iPhone goes off too. Nothing is written before Save, so the strap is
/// written to once.
struct SmartAlarmEditSheet: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let now: Date

    @State private var draft: SmartWakeSettings
    @State private var isSaved = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    init(snapshot: SmartAlarmSnapshot, actions: SmartAlarmActions, now: Date) {
        self.snapshot = snapshot
        self.actions = actions
        self.now = now
        _draft = State(initialValue: SmartAlarmDraft.start(snapshot, schedule: SmartAlarmDraft.sleepSchedule()))
    }

    var body: some View {
        NavigationStack {
            List {
                timeSection
                earlySection
                phoneSection
            }
            .navigationTitle("Alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }
        .tint(Theme.accent)
        .onDisappear { askForPermission() }
    }

    // MARK: Sections

    private var timeSection: some View {
        Section {
            VStack(spacing: 16) {
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                SmartAlarmDayChips(days: $draft.weekdays)
            }
            .padding(.bottom, 4)
        } footer: {
            Text(SmartAlarmDraft.coming(draft, over: snapshot.settings, at: now))
        }
    }

    private var earlySection: some View {
        Section {
            if typeSize.isAccessibilitySize {
                // A segmented control keeps its small letters.
                earlyPicker.pickerStyle(.inline)
            } else {
                earlyPicker.pickerStyle(.segmented)
            }
        } header: {
            Text("Vibrate early")
        } footer: {
            Text(SmartAlarmDraft.cost(windowMinutes: draft.windowMinutes, at: SmartAlarmNotice.clock(time.wrappedValue)))
        }
    }

    private var earlyPicker: some View {
        Picker("Vibrate early", selection: $draft.windowMinutes) {
            ForEach(SmartWakeSettings.windowChoices, id: \.self) { minutes in
                Text(SmartAlarmDraft.choice(minutes)).tag(minutes)
            }
        }
        .labelsHidden()
    }

    private var phoneSection: some View {
        Section {
            Toggle(isOn: $draft.phoneRings) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The iPhone goes off too")
                    Text("2 min after the strap").font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(verbatim: "iPhone")
        } footer: {
            Text(SmartAlarmDraft.phoneNote(rings: draft.phoneRings, snapshot))
        }
    }

    private var time: Binding<Date> {
        Binding(get: { SmartAlarmDraft.date(of: draft.minuteOfDay) },
                set: { draft.minuteOfDay = SmartAlarmDraft.minuteOfDay(of: $0) })
    }

    // MARK: Saving

    /// Whoever changes an alarm that is off wants it on, as in the Clock app.
    private func save() {
        draft.isOn = true
        actions.save(draft)
        isSaved = true
        dismiss()
    }

    /// Only once the sheet is gone and the alarm can be seen: iOS shows each question a single time.
    private func askForPermission() {
        guard isSaved else { return }
        let actions = actions, phoneRings = draft.phoneRings
        Task {
            if phoneRings { _ = await actions.askForAlarms() }
            _ = await actions.askForNotices()
        }
    }
}

/// The days of the week as round buttons, in the calendar's own order. None: once.
struct SmartAlarmDayChips: View {
    @Binding var days: Set<Int>

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private let calendar = Calendar.current
    private var isLarge: Bool { typeSize.isAccessibilitySize }
    private var side: CGFloat { isLarge ? 72 : 44 }

    var body: some View {
        let week = SmartAlarmDraft.week(calendar)
        if isLarge {
            VStack(spacing: 8) {
                HStack(spacing: 0) { ForEach(week.prefix(4), id: \.self) { chip($0) } }
                HStack(spacing: 0) {
                    ForEach(week.suffix(3), id: \.self) { chip($0) }
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        } else {
            HStack(spacing: 0) { ForEach(week, id: \.self) { chip($0) } }
        }
    }

    private func chip(_ weekday: Int) -> some View {
        let isOn = days.contains(weekday)
        return Button {
            if isOn { days.remove(weekday) } else { days.insert(weekday) }
        } label: {
            Text(calendar.veryShortStandaloneWeekdaySymbols[weekday - 1])
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ink(isOn))
                .frame(maxWidth: .infinity, minHeight: side)
                .background {
                    Circle()
                        .fill(isOn ? Theme.sleep : Color(uiColor: .tertiarySystemFill))
                        .frame(maxWidth: side, maxHeight: side)
                        .padding(.horizontal, 1.5)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityLabel(calendar.standaloneWeekdaySymbols[weekday - 1])
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// White on the bright violet of dark mode is too faint.
    private func ink(_ isOn: Bool) -> Color {
        guard isOn else { return .primary }
        return scheme == .dark ? .black : .white
    }
}
