import OpenCircuitKit
import SwiftUI
import UIKit

/// The alarm's page, with the real alarm. It answers one question: is the next morning covered?
struct SmartAlarmView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mark = SmartAlarmArrival.Mark()

    var body: some View {
        let arrival = SmartAlarmArrival.shared
        if ActiveDeviceChoiceStore.shared.isHelio {
            SmartAlarmFeed { SmartAlarmScreen(snapshot: $0, actions: $1, moment: $2) }
                .onAppear { arrival.pageOnScreen = mark }
                .onDisappear { if arrival.pageOnScreen === mark { arrival.pageOnScreen = nil } }
        } else {
            // The ring was chosen on another tab, and there is nothing left to show here.
            Theme.pageBackground.onAppear { dismiss() }
        }
    }
}

/// The page itself, from plain values: the demo screens and the tests bring their own.
struct SmartAlarmScreen: View {
    let snapshot: SmartAlarmSnapshot
    let actions: SmartAlarmActions
    let moment: SmartAlarmMoment

    private enum Sheet: String, Identifiable {
        case edit, test, how
        var id: String { rawValue }
    }

    private enum Page: Hashable { case strapSetup, strapAlarms, mornings }

    @State private var sheet: Sheet?
    @State private var page: Page?
    /// The last morning whose marks have grown on the dial.
    @AppStorage("smartAlarm.replayed.v1") private var replayed = 0.0
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let story = SmartAlarmStory.tell(snapshot, at: moment.now, isSettling: moment.isSettling)
        // The sheets hang on this, not on what is inside: an open one stays open when the page behind it changes.
        GeometryReader { space in
            if story.face == .firstTime {
                SmartAlarmFirstTimeView(dial: story.dial) { sheet = .edit }
            } else {
                list(story, width: space.size.width)
            }
        }
        .background(Theme.pageBackground)
        .navigationTitle("Smart wake alarm")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if story.canEdit {
                ToolbarItem(placement: .topBarTrailing) { Button("Edit") { sheet = .edit } }
            }
        }
        .sheet(item: $sheet) { sheetView($0) }
        // Whoever closed the test to wait for the alarms is asked all the same, or told that nothing will go off.
        .onChange(of: testHasNews, initial: true) { _, hasNews in
            if hasNews, sheet == nil { sheet = .test }
        }
        .navigationDestination(item: $page) { pageView($0) }
        .onChange(of: story.headline?.text ?? story.spoken) { _, news in
            UIAccessibility.post(notification: .announcement, argument: news)
        }
    }

    private func list(_ story: SmartAlarmStory, width: CGFloat) -> some View {
        List {
            Section {
                SmartAlarmHero(story: story, pageWidth: width, replays: replays(story), perform: perform, iAmUp: actions.iAmAwake)
                    .onAppear { if replays(story) { replayed = lastMorning } }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            if !story.rows.isEmpty { rows(story) }
            if story.showsControls { controls(story) }
        }
        .listStyle(.insetGrouped)
        // Enough for the time above the dial, and the rows stay above the tab bar.
        .contentMargins(.top, 22, for: .scrollContent)
        .animation(reduceMotion ? nil : .default, value: story)
    }

    // MARK: Below the hero

    /// What will still happen, and how sure each part of it is.
    private func rows(_ story: SmartAlarmStory) -> some View {
        Section {
            ForEach(story.rows) { row in
                SmartAlarmRowView(row: row)
                    // From the words on, like the rows' own; from the edge when a row without a mark follows.
                    .alignmentGuide(.listRowSeparatorLeading) { _ in row.id == story.rows.last?.id ? 0 : 30 }
            }
            if let quiet = story.quietStrap { Button(quiet, action: actions.skipNext) }
            if story.face == .morning { alarmSwitch }
        } header: {
            Text(story.rowsTitle)
        } footer: {
            if let footer = story.footer { Text(footer) }
        }
    }

    private func controls(_ story: SmartAlarmStory) -> some View {
        Section {
            // In the morning it sits with the next alarm.
            if story.face != .morning || story.rows.isEmpty { alarmSwitch }
            if story.canTest {
                SmartAlarmTestRow(tested: SmartAlarmControls.tested(snapshot.lastRehearsal?.at, at: moment.now)) { sheet = .test }
            }
            if !snapshot.mornings.isEmpty {
                SmartAlarmLinkRow(title: String(localized: "Past mornings")) { page = .mornings }
            }
            SmartAlarmLinkRow(title: String(localized: "How it works")) { sheet = .how }
        }
    }

    private var alarmSwitch: some View { SmartAlarmSwitch(snapshot: snapshot, actions: actions, now: moment.now) }

    private var testHasNews: Bool {
        switch snapshot.rehearsal {
        case .asking, .failed, .strapFull: return true
        case .idle, .preparing, .waiting: return false
        }
    }

    // MARK: Where it leads

    @ViewBuilder
    private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .edit: SmartAlarmEditSheet(snapshot: snapshot, actions: actions, now: moment.now)
        case .test: SmartAlarmTestSheet(snapshot: snapshot, actions: actions, now: moment.now)
        case .how: SmartAlarmHowSheet(settings: snapshot.settings)
        }
    }

    @ViewBuilder
    private func pageView(_ page: Page) -> some View {
        switch page {
        case .strapSetup: HelioSetupView()
        case .strapAlarms: HelioAlarmsView(connection: HelioConnection.shared)
        case .mornings: SmartAlarmMorningsView(mornings: snapshot.mornings, files: actions.nightFiles, now: moment.now)
        }
    }

    private func perform(_ action: SmartAlarmStory.Action) {
        switch action {
        case .test: sheet = .test
        case .allow: Task { _ = await actions.askForAlarms() }
        case .openSettings: if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .setUpStrap: page = .strapSetup
        case .saveAgain: actions.save(snapshot.settings)
        case .storeOnStrapAgain: actions.writeAgain()
        case .showStrapAlarms: page = .strapAlarms
        case .reconnect: actions.reconnect()
        case .undo: actions.unskip()
        }
    }

    // MARK: The replay

    private var lastMorning: Double { snapshot.mornings.first?.deadline.timeIntervalSinceReferenceDate ?? 0 }

    /// The first look at a morning: its marks grow, minute by minute. Only once.
    private func replays(_ story: SmartAlarmStory) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if DemoData.isRequested { return false }
        #endif
        return story.face == .morning && lastMorning != replayed
    }
}
