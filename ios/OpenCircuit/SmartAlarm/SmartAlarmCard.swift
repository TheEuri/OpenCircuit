import OpenCircuitKit
import SwiftUI

/// The alarm in one look, on the Sleep tab and, at night, on Today: one time, one word, one line, one detail. The
/// whole card opens the alarm's page. It has no switch: a stray tap on a scrolling card must not turn an alarm off.
struct SmartAlarmCard: View {
    let story: SmartAlarmStory

    @Environment(\.dynamicTypeSize) private var typeSize

    private var card: SmartAlarmStory.Card { story.card }

    var body: some View {
        OCCard(spacing: 12) {
            CardTitleRow(title: String(localized: "SMART WAKE ALARM")) {
                Image(systemName: "alarm.waves.left.and.right").foregroundStyle(Theme.sleep)
            } trailing: {
                if card.time == nil {
                    Text(SmartAlarmStory.off).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                KeylineGlyph(.chevronRight, size: 12, relativeTo: .caption).foregroundStyle(.tertiary)
            }
            HStack(spacing: 12) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize {
                    SmartAlarmDial(model: card.time == nil ? .off : story.dial, size: 72, isSmall: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var words: some View {
        if let time = card.time {
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        figures(time)
                        word
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        figures(time)
                        word
                    }
                }
                if let line = card.line {
                    SmartAlarmLineLabel(line: line, sign: 16, relativeTo: .subheadline)
                        .font(.subheadline.weight(.semibold))
                }
                if !card.detail.isEmpty {
                    Text(card.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text(card.detail).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func figures(_ time: Date) -> some View {
        SmartAlarmTimeText(time: time).foregroundStyle(story.centre.isDim ? .secondary : .primary)
    }

    private var word: some View {
        Text(card.word).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private var spoken: String {
        let name = String(localized: "Smart wake alarm")
        return (card.time == nil ? [name, SmartAlarmStory.off, card.spoken] : [name, card.spoken]).joined(separator: ". ")
    }
}
