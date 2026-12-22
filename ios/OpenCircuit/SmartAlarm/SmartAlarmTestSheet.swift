import OpenCircuitKit
import SwiftUI
import UIKit

/// Three minutes that show whether the alarm wakes this person: the strap, then the iPhone, then a question about each.
/// An iPhone that stays silent in the morning has no part in it. The page follows `snapshot.rehearsal`, so it can be
/// closed and opened again at any point.
struct SmartAlarmTestSheet: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let now: Date

    /// What the person has just answered. The test itself is over by then, and nobody else keeps this page open.
    @State private var result: SmartAlarmTestResult?
    @Environment(\.dismiss) private var dismiss

    init(snapshot: SmartAlarmSnapshot, actions: SmartAlarmActions, now: Date, result: SmartAlarmTestResult? = nil) {
        self.snapshot = snapshot
        self.actions = actions
        self.now = now
        _result = State(initialValue: result)
    }

    var body: some View {
        NavigationStack {
            step
                .navigationTitle("Test")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .tint(Theme.accent)
        .animation(.easeInOut(duration: 0.25), value: snapshot.rehearsal)
        // Every phase is another page to VoiceOver.
        .onChange(of: snapshot.rehearsal) { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        .onDisappear { forgetFailure() }
    }

    @ViewBuilder
    private var step: some View {
        switch snapshot.rehearsal {
        case .idle:
            if let result {
                SmartAlarmTestOutcome(result: result, phoneIsRealAlarm: snapshot.phoneIsRealAlarm, playOnPhone: actions.tryOnPhone,
                                      again: again) { dismiss() }
            } else {
                SmartAlarmTestStart(snapshot: snapshot, actions: actions, now: now, start: start)
            }
        case .preparing, .waiting, .failed, .strapFull:
            SmartAlarmTestProgress(phase: snapshot.rehearsal, canRetry: snapshot.isConnected, retry: start,
                                   cancel: actions.cancelRehearsal)
        case .asking(let plan):
            SmartAlarmTestQuestions(plan: plan) { felt, heard in
                result = SmartAlarmTestResult(plan: plan, feltStrap: felt, heardPhone: heard)
                actions.answerRehearsal(felt, heard)
            }
        }
    }

    /// iOS asks only the first time, and only for an iPhone that goes off too.
    private func start() {
        let asks = snapshot.settings.phoneRings
        Task {
            if asks { _ = await actions.askForAlarms() }
            actions.startRehearsal()
            result = nil
        }
    }

    private func again() {
        if snapshot.isConnected { start() } else { result = nil }
    }

    /// A running test goes on without this page. One that failed has been read, and is no news the next time.
    private func forgetFailure() {
        if [.failed, .strapFull].contains(snapshot.rehearsal) { actions.cancelRehearsal() }
    }

    /// Seconds until `SmartAlarmRehearsal.plan(at:)` names a later minute: a little before the minute itself changes.
    static func planLasts(from now: Date) -> TimeInterval {
        60 - (now.timeIntervalSinceReferenceDate + SmartAlarmRehearsal.leastNotice).truncatingRemainder(dividingBy: 60)
    }
}

struct SmartAlarmTestResult: Equatable {
    let plan: SmartAlarmRehearsal.Plan
    let feltStrap: Bool
    /// nil: the iPhone had no part in the test.
    let heardPhone: Bool?
    var isGood: Bool { feltStrap && heardPhone != false }
}

// MARK: - Before

/// What to do, what will happen, and when.
private struct SmartAlarmTestStart: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let now: Date
    let start: () -> Void

    /// The strap gave no answer to a vibration that was only to be felt.
    @State private var isUnanswered = false
    @State private var later: Date?

    var body: some View {
        let plan = SmartAlarmRehearsal.plan(at: max(now, later ?? now), withPhone: withPhone)
        List {
            SmartAlarmTestHeading(title: String(localized: "Three minutes now"), text: purpose)
            Section {
                SmartAlarmTestStep(number: 1, title: String(localized: "Put the strap on"))
                SmartAlarmTestStep(number: 2, title: String(localized: "Leave the iPhone as it is at night"),
                                   text: String(localized: "In silent mode, with Sleep Focus on. After you start, lock the screen."))
            } header: {
                Text("Before you start")
            }
            Section {
                SmartAlarmRowView(row: strapRow(plan))
                if let phoneAt = plan.phoneAt { SmartAlarmRowView(row: phoneRow(at: phoneAt)) }
            } header: {
                Text("What will happen")
            } footer: {
                if !withPhone { Text("The iPhone stays silent, as it would at \(alarmTime).") }
            }
        }
        .smartAlarmPinned {
            SmartAlarmMainButton(title: String(localized: "Start"), action: start).disabled(!snapshot.isConnected)
            if !snapshot.isConnected { note(.init(text: String(localized: "Keep the strap near the iPhone"))) }
            Button(snapshot.isTrying ? String(localized: "Vibrating…") : String(localized: "Just feel the vibration"), action: feel)
                .disabled(!snapshot.isConnected || snapshot.isTrying)
            if isUnanswered { note(.init(tone: .attention, text: String(localized: "The strap didn't answer."))) }
        }
        .task(id: now) {
            let left = SmartAlarmTestSheet.planLasts(from: now) + 0.05
            try? await Task.sleep(for: .seconds(left))
            if !Task.isCancelled { later = now.addingTimeInterval(left) }
        }
    }

    private var purpose: String {
        withPhone ? String(localized: "To find out today, and not at \(alarmTime), whether you feel the strap and hear the iPhone.")
            : String(localized: "To find out today, and not at \(alarmTime), whether you feel the strap.")
    }

    private var alarmTime: String { SmartAlarmNotice.clock(SmartAlarmDraft.date(of: snapshot.settings.minuteOfDay)) }

    /// Unless the alarm leaves it out, or iOS does.
    private var withPhone: Bool { snapshot.settings.phoneRings && snapshot.phoneState != .notAllowed(.denied) }

    private func strapRow(_ plan: SmartAlarmRehearsal.Plan) -> SmartAlarmStory.Row {
        .init(mark: .strap, title: String(localized: "The strap vibrates"), value: SmartAlarmNotice.clock(plan.strapAt),
              line: .init(text: String(localized: "Tap it a few times to stop it.")))
    }

    private func phoneRow(at time: Date) -> SmartAlarmStory.Row {
        let line = snapshot.phoneIsRealAlarm ? String(localized: "Stop it like any alarm.")
            : String(localized: "As a notification. Silent mode or a Focus can mute it.")
        return .init(mark: .phone, title: String(localized: "The iPhone goes off"), value: SmartAlarmNotice.clock(time), line: .init(text: line))
    }

    private func note(_ line: SmartAlarmStory.Line) -> some View {
        SmartAlarmLineLabel(line: line).font(.footnote).foregroundStyle(.secondary)
    }

    private func feel() {
        isUnanswered = false
        Task { isUnanswered = await !actions.tryOnStrap() }
    }
}

/// The page's own first words, on its background, in line with the words of the cards.
private struct SmartAlarmTestHeading: View {
    let title: String
    var text: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let text { Text(text).font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        }
    }
}

private struct SmartAlarmTestStep: View {
    let number: Int
    let title: String
    var text: String?

    @ScaledMetric(relativeTo: .subheadline) private var circle: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(number))
                .font(.subheadline.weight(.semibold))
                .frame(width: circle, height: circle)
                .background { Circle().fill(Color(uiColor: .tertiarySystemFill)) }
                // As wide as the column of marks in the rows further down.
                .frame(width: max(18, circle - 4), height: lineHeight)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                if let text { Text(text).font(.caption).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - During

/// The same picture from the first second on: the strap's mark lights up when the strap has confirmed, and all of them go
/// out when it hasn't, or can't.
private struct SmartAlarmTestProgress: View {
    let phase: SmartAlarmRehearsal.Phase
    let canRetry: Bool
    let retry: () -> Void
    let cancel: () -> Void

    @State private var showsStrapAlarms = false

    var body: some View {
        List {
            Section {
                picture.padding(.vertical, 10)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 18, for: .scrollContent)
        .smartAlarmPinned { buttons }
        .navigationDestination(isPresented: $showsStrapAlarms) { HelioAlarmsView(connection: HelioConnection.shared) }
    }

    @ViewBuilder
    private var buttons: some View {
        switch phase {
        case .failed:
            SmartAlarmMainButton(title: String(localized: "Try again"), action: retry).disabled(!canRetry)
        case .strapFull:
            SmartAlarmMainButton(title: SmartAlarmStory.Action.showStrapAlarms.title) { showsStrapAlarms = true }
            Button("Try again", action: retry).disabled(!canRetry)
        case .idle, .preparing, .waiting, .asking:
            Button("Cancel the test", action: cancel)
        }
    }

    private var picture: SmartAlarmPicture {
        switch phase {
        case .preparing(let plan):
            let text = String(localized: "Saving the test on the strap…")
            return SmartAlarmPicture(dial: dial(plan, isSaved: false), middle: .words(centre(plan)), headline: .init(text: text),
                                     isWorking: true, spoken: text)
        case .waiting(let plan):
            let text = String(localized: "Lock the iPhone now"), detail = whatComes(plan)
            return SmartAlarmPicture(dial: dial(plan, isSaved: true), middle: .words(centre(plan)), headline: .init(text: text),
                                     detail: detail, spoken: "\(text). \(detail)")
        case .strapFull:
            return nothingSet(String(localized: "Delete an alarm from the strap"),
                              String(localized: "The strap is full (10 alarms).") + " "
                                  + String(localized: "The test needs room for one more, for a few minutes."))
        case .failed, .idle, .asking:
            return nothingSet(String(localized: "The strap didn't save the test"),
                              String(localized: "Nothing will go off. Keep it near the iPhone and try again."))
        }
    }

    private func nothingSet(_ text: String, _ detail: String) -> SmartAlarmPicture {
        SmartAlarmPicture(dial: .off, middle: .sign(.circleAlert, .orange), headline: .init(text: text), detail: detail,
                          spoken: "\(text). \(detail)")
    }

    private func whatComes(_ plan: SmartAlarmRehearsal.Plan) -> String {
        let strap = SmartAlarmNotice.clock(plan.strapAt)
        guard let phone = plan.phoneAt.map(SmartAlarmNotice.clock) else { return String(localized: "The strap vibrates at \(strap).") }
        return String(localized: "The strap vibrates at \(strap) and the iPhone goes off at \(phone).")
    }

    private func dial(_ plan: SmartAlarmRehearsal.Plan, isSaved: Bool) -> SmartAlarmDialModel {
        SmartAlarmDialModel(deadline: plan.strapAt, windowMinutes: 0, strapIsSet: isSaved, phoneAt: plan.phoneAt)
    }

    private func centre(_ plan: SmartAlarmRehearsal.Plan) -> SmartAlarmStory.Centre {
        .init(eyebrow: String(localized: "The strap vibrates"), time: plan.strapAt)
    }
}

// MARK: - After

/// Only the person knows. The last answer sends them.
private struct SmartAlarmTestQuestions: View {
    let plan: SmartAlarmRehearsal.Plan
    let answer: (Bool, Bool?) -> Void

    @State private var felt: Bool?
    @State private var heard: Bool?

    var body: some View {
        List {
            SmartAlarmTestHeading(title: String(localized: "How did it go?"))
            Section {
                question(String(localized: "Did you feel the strap at \(SmartAlarmNotice.clock(plan.strapAt))?"), $felt)
            }
            if let phoneAt = plan.phoneAt {
                Section {
                    question(String(localized: "Did you hear the iPhone at \(SmartAlarmNotice.clock(phoneAt))?"), $heard)
                } footer: {
                    Text("If either one failed, the app says what to do and you can test again.")
                }
            }
        }
        .listSectionSpacing(14)
        .task(id: [felt, heard]) {
            guard let felt, heard != nil || plan.phoneAt == nil else { return }
            // Long enough to see the last choice, and to take it back.
            try? await Task.sleep(for: .seconds(0.4))
            if !Task.isCancelled { answer(felt, heard) }
        }
    }

    private func question(_ text: String, _ choice: Binding<Bool?>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.headline).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SmartAlarmCapsuleButton(title: String(localized: "No"), isChosen: choice.wrappedValue == false) { choice.wrappedValue = false }
                SmartAlarmCapsuleButton(title: String(localized: "Yes"), isChosen: choice.wrappedValue == true) { choice.wrappedValue = true }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text)
    }
}

/// Everything noticed: done. Otherwise what to do about the one that wasn't.
private struct SmartAlarmTestOutcome: View {
    let result: SmartAlarmTestResult
    let phoneIsRealAlarm: Bool
    let playOnPhone: () -> Date
    let again: () -> Void
    let close: () -> Void

    /// The iPhone's sound has been asked for and is still to come.
    @State private var playsAt: Date?
    @Environment(\.openURL) private var openURL

    var body: some View {
        if result.isGood { good } else { advice }
    }

    private var good: some View {
        let isAlone = result.plan.phoneAt == nil
        let text = isAlone ? String(localized: "The strap works") : String(localized: "Both work")
        let detail = isAlone ? String(localized: "You felt it vibrate.") : String(localized: "You felt the strap and heard the iPhone.")
        let dial = SmartAlarmDialModel(deadline: result.plan.strapAt, windowMinutes: 0, phoneAt: result.plan.phoneAt)
        return List {
            Section {
                SmartAlarmPicture(dial: dial, middle: .sign(.circleCheck, Theme.steps), headline: .init(text: text), detail: detail,
                                  spoken: "\(text). \(detail)")
                    .padding(.vertical, 10)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 18, for: .scrollContent)
        .smartAlarmPinned { SmartAlarmMainButton(title: String(localized: "Done"), action: close) }
    }

    private var advice: some View {
        List {
            if !result.feltStrap {
                Section {
                    card(String(localized: "Make the strap snug"), String(localized: "It shouldn't slide on your arm. Then test again."))
                }
            }
            if result.heardPhone == false {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        card(String(localized: "Turn the iPhone up"), phoneAdvice)
                        SmartAlarmCapsuleButton(title: playTitle, action: play).disabled(playsAt != nil)
                        if playsAt != nil {
                            // On an iPhone in use iOS shows it without the full sound.
                            Text("Lock the iPhone now").font(.subheadline.weight(.semibold))
                        }
                        SmartAlarmCapsuleButton(title: String(localized: "Open Settings"), action: openSettings)
                    }
                }
            }
        }
        .listSectionSpacing(14)
        .smartAlarmPinned { SmartAlarmMainButton(title: String(localized: "Test again"), action: again) }
        .task(id: playsAt) {
            guard let playsAt else { return }
            try? await Task.sleep(for: .seconds(max(0, playsAt.timeIntervalSinceNow) + 2))
            if !Task.isCancelled { self.playsAt = nil }
        }
    }

    private func card(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SmartAlarmLineLabel(line: .init(tone: .attention, text: title), sign: 18, relativeTo: .headline).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// Before iOS 26 it is a notification, and what mutes it isn't the volume.
    private var phoneAdvice: String {
        phoneIsRealAlarm ? String(localized: "Raise the volume in Settings, and check that OpenCircuit may use alarms.")
            : SmartAlarmDraft.notificationNote
    }

    private var playTitle: String {
        playsAt.map { String(localized: "The iPhone goes off at \(SmartAlarmNotice.clock($0))") } ?? String(localized: "Play it in 10 seconds")
    }

    private func play() { playsAt = playOnPhone() }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}
