import OpenCircuitKit
import SwiftUI

/// What the page shows until an alarm was saved once: the picture, and what each of its marks does.
struct SmartAlarmFirstTimeView: View {
    let dial: SmartAlarmDialModel
    let choose: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    private static let dialSize: CGFloat = 196

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 18) {
                    picture.frame(maxWidth: .infinity)
                    point(String(localized: "At the set time"),
                          String(localized: "The strap vibrates. The alarm is saved on it and doesn't need the iPhone.")) {
                        SmartAlarmMark(kind: .strap)
                    }
                    point(String(localized: "A little earlier, if there's a sign"),
                          String(localized: "If your heart rate jumps in the 15 minutes before, the way it does when someone starts to wake up.")) {
                        SmartAlarmMark(kind: .window)
                    }
                    point(String(localized: "Two minutes later"),
                          String(localized: "The iPhone goes off, in case the strap didn't wake you. iOS will ask for your permission.")) {
                        SmartAlarmMark(kind: .phone)
                    }
                    point(String(localized: "What it won't do"),
                          String(localized: "It doesn't know your sleep stage and doesn't promise a better morning. For the first weeks, keep your usual alarm on too.")) {
                        KeylineGlyph(.info, size: 20).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 16)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 18, for: .scrollContent)
        .smartAlarmPinned { SmartAlarmMainButton(title: String(localized: "Choose the time"), action: choose) }
        .toolbar(.hidden, for: .tabBar)
    }

    @ViewBuilder
    private var picture: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 0) {
                if let centre { SmartAlarmCentre(centre: centre) }
                SmartAlarmDial(model: dial, size: Self.dialSize)
            }
        } else {
            SmartAlarmDial(model: dial, size: Self.dialSize) {
                if let centre { SmartAlarmCentre(centre: centre, dialSize: Self.dialSize) }
            }
        }
    }

    /// The dial names the first minute of the window. The wake-up time comes that many minutes after it.
    private var centre: SmartAlarmStory.Centre? {
        guard let label = dial.label else { return nil }
        let minutes = (dial.top - label.minute + 60) % 60
        return .init(eyebrow: String(localized: "Wake up by"), time: label.time.addingTimeInterval(TimeInterval(minutes * 60)))
    }

    private func point<Lead: View>(_ title: String, _ text: String, @ViewBuilder lead: () -> Lead) -> some View {
        HStack(alignment: .top, spacing: 14) {
            lead().frame(width: 22, height: lineHeight)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
