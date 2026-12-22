import SwiftUI

// The pieces the alarm's screens share: the time, the line that says how sure something is, and the row that ties
// a mark of the dial to its words.

/// A time in the app's big rounded figures. "AM" and "PM" are smaller, on whichever side the language puts them.
struct SmartAlarmTimeText: View {
    let time: Date
    /// Points, for a time in the middle of a dial. nil: the size of a tab's hero number, growing with the text size.
    var size: CGFloat?

    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 40

    var body: some View {
        Text(figures)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.numericText())
    }

    private var figures: AttributedString {
        let size = size ?? heroSize
        var text = time.formatted(Date.FormatStyle(date: .omitted, time: .shortened).attributed)
        text.font = .system(size: size, weight: .bold, design: .rounded)
        for run in text.runs where run.dateField == .amPM {
            text[run.range].font = .system(size: size * 0.42, weight: .bold, design: .rounded)
        }
        return text
    }
}

/// The time in the middle of the dial, with the words above and below it.
struct SmartAlarmCentre: View {
    let centre: SmartAlarmStory.Centre
    /// The dial's own size; nil when the words stand alone, at the largest text sizes.
    var dialSize: CGFloat?

    /// Alone the time starts as big as in the dial, and grows with the text size.
    @ScaledMetric(relativeTo: .largeTitle) private var aloneSize: CGFloat = 56

    var body: some View {
        VStack(spacing: dialSize == nil ? 6 : 2) {
            Text(centre.eyebrow).font(.subheadline).foregroundStyle(.secondary)
            SmartAlarmTimeText(time: centre.time, size: dialSize.map { $0 * 0.212 } ?? aloneSize)
                .foregroundStyle(centre.isDim ? .secondary : .primary)
            if !centre.tail.isEmpty { Text(centre.tail).font(.subheadline).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        // Inside the ring of marks, whose longest one reaches 34 of 264 points in.
        .frame(maxWidth: dialSize.map { $0 * 0.68 })
    }
}

/// A sign and a sentence. The sign never stands alone: colour and shape only repeat what the words say.
struct SmartAlarmLineLabel: View {
    let line: SmartAlarmStory.Line
    /// The sign's points beside a caption; 16 beside a subheadline, 21 beside a title.
    var sign: CGFloat = 13
    var relativeTo: Font.TextStyle = .caption

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sign / 3) {
            switch line.tone {
            case .good: glyph(.circleCheck).foregroundStyle(Theme.steps)
            case .attention: glyph(.circleAlert).foregroundStyle(.orange)
            case .quiet: EmptyView()
            }
            Text(line.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Centred on the capitals beside it.
    private func glyph(_ icon: KeylineIcon) -> some View {
        KeylineGlyph(icon, size: sign, relativeTo: relativeTo)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - $0.height / 6 }
    }
}

/// One thing that will happen: its mark on the dial, what it is, when, and how sure that is.
struct SmartAlarmRowView: View {
    let row: SmartAlarmStory.Row

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SmartAlarmMark(kind: row.mark)
                .frame(width: 18, height: lineHeight)
            VStack(alignment: .leading, spacing: 3) {
                if typeSize.isAccessibilitySize {
                    title
                    if !row.value.isEmpty { value }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        title
                        Spacer(minLength: 0)
                        value
                    }
                }
                if let line = row.line {
                    SmartAlarmLineLabel(line: line).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(row.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
    }

    private var value: some View {
        // On a line of its own it may wrap: two times don't fit across at the largest sizes.
        Text(row.value).font(.subheadline.weight(.semibold)).monospacedDigit()
            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
    }
}
