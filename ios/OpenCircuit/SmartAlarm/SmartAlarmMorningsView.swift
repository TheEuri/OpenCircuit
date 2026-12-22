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
        List {
            Section {
                SmartAlarmStripView(strip: SmartAlarmStrip(mornings, until: now))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 0, trailing: 20))
            }
            Section {
                totals(SmartAlarmTally(mornings))
            } header: {
                Text("In total")
            } footer: {
                Text("Only you can tell whether it's worth it. To keep just the set time, tap Edit on the alarm screen.")
            }
            Section {
                ForEach(mornings) { morning in
                    NavigationLink {
                        SmartAlarmMorningPage(morning: morning, files: files, now: now)
                    } label: {
                        LabeledContent(SmartAlarmMornings.day(morning, now: now), value: SmartAlarmMornings.result(morning))
                    }
                }
            } header: {
                Text("Mornings")
            }
        }
        .navigationTitle("Past mornings")
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.accent)
    }

    /// The three that matter always, so the page looks the same every day. The others only once they have happened.
    @ViewBuilder
    private func totals(_ tally: SmartAlarmTally) -> some View {
        count(.strap, String(localized: "Vibrated early"), tally.early,
              String(localized: "On average, \(String(tally.minutesEarly)) min before the set time."))
        count(.waited, String(localized: "Waited for the set time"), tally.waited, String(localized: "No clear sign before."))
        if tally.upFirst > 0 { count(.waited, String(localized: "Up first"), tally.upFirst, nil) }
        if tally.onlyOnTime > 0 { count(.waited, String(localized: "Only at the set time"), tally.onlyOnTime, String(localized: "As you chose.")) }
        count(.unheard, String(localized: "Not followed"), tally.notFollowed,
              tally.problems.map(SmartAlarmMornings.cause).joined(separator: " "))
        if let battery = tally.battery {
            SmartAlarmFact(title: String(localized: "Strap battery"), value: battery.formatted(.percent),
                           note: String(localized: "Average use per night followed."), isIndented: true)
        }
    }

    private func count(_ mark: SmartAlarmMark.Kind, _ title: String, _ count: Int, _ note: String?) -> some View {
        let line = note.flatMap { count > 0 ? SmartAlarmStory.Line(text: $0) : nil }
        return SmartAlarmRowView(row: .init(mark: mark, title: title, value: String(count), line: line))
    }
}

/// The dial's marks laid out by date: they hang from the set time, and a longer one is an earlier vibration. The rows
/// under it say the same, so VoiceOver reads only those.
private struct SmartAlarmStripView: View {
    let strip: SmartAlarmStrip

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 6) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(strip.marks.indices, id: \.self) { mark(strip.marks[$0]).frame(maxWidth: .infinity) }
                }
                .frame(height: 50, alignment: .top)
                HStack {
                    Text(strip.firstDay.formatted(.dateTime.day().month(.abbreviated)))
                    Spacer()
                    Text("today")
                }
                .font(.caption)
            }
            Text("One mark for each morning. The longer, the earlier.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func mark(_ mark: SmartAlarmStrip.Mark?) -> some View {
        switch mark {
        case .early(let minutes): Capsule().fill(Theme.sleep).frame(width: 5, height: length(minutes))
        case .onTime: Capsule().fill(SmartAlarmMark.light(contrast)).frame(width: 3, height: 8)
        case .notFollowed: Circle().fill(Color.secondary).frame(width: 3.4, height: 3.4)
        case nil: Color.clear.frame(width: 1, height: 1)
        }
    }

    private func length(_ minutes: Int) -> CGFloat {
        let share = min(CGFloat(minutes) / CGFloat(strip.longest), 1)
        return 8 + 42 * share
    }
}

/// One past morning: the page's own picture of it, the few facts that were kept, and the night's record while there is one.
struct SmartAlarmMorningPage: View {
    let morning: SmartWakeMorning
    let files: () -> [URL]
    let now: Date

    @State private var isSharing = false

    var body: some View {
        let file = SmartAlarmMornings.file(of: morning, in: files())
        List {
            Section {
                picture
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            Section { facts }
            if file != nil {
                Section {
                    Button("Share this night's record") { isSharing = true }
                } footer: {
                    Text("A text file with the time of each reading, your heart rate and what the app and the strap did. It only leaves the iPhone if you send it.")
                }
            }
        }
        .sheet(isPresented: $isSharing) {
            if let file { ShareActivityView(url: file) }
        }
        .navigationTitle(SmartAlarmMornings.day(morning, now: now))
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.accent)
    }

    private var picture: SmartAlarmPicture {
        let story = SmartAlarmMornings.story(morning)
        return SmartAlarmPicture(dial: story.dial, middle: .words(story.centre), headline: story.headline, detail: story.detail,
                                 spoken: story.spoken)
    }

    @ViewBuilder
    private var facts: some View {
        SmartAlarmFact(title: String(localized: "Set time"), value: SmartAlarmNotice.clock(morning.deadline))
        if let followed = SmartAlarmMornings.followed(morning) {
            SmartAlarmFact(title: String(localized: "Minutes followed"),
                           value: String(localized: "\(String(followed.minutes)) of \(String(followed.of))"))
        }
        if let start = morning.batteryAtStart, let end = morning.batteryAtEnd {
            SmartAlarmFact(title: String(localized: "Strap battery"), value: String(localized: "From \(String(start))% to \(String(end))%"))
        }
    }
}
