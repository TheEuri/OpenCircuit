import OpenCircuitKit
import SwiftUI

// The pieces the alarm's sheets share: the button that stays in reach, a fact with a line about it, and the dial with
// its meaning under it.

/// The one thing to do on a page. In dark mode its words are black: white is too faint on the bright accent.
struct SmartAlarmMainButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(ink).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(Theme.accent)
    }

    private var ink: Color {
        guard isEnabled else { return .secondary }
        return scheme == .dark ? .black : .white
    }
}

extension View {
    /// Buttons under a text that scrolls. Their words stop growing earlier than the text does, as in the system's own
    /// bars, or they would cover it.
    func smartAlarmPinned<Buttons: View>(@ViewBuilder _ buttons: () -> Buttons) -> some View {
        let content = buttons()
        return safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 14) { content }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .background(.bar)
        }
    }
}

/// One of the choices inside a card.
struct SmartAlarmCapsuleButton: View {
    let title: String
    var isChosen = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background { shape.fill(isChosen ? Theme.accent : Color(uiColor: .tertiarySystemFill)) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }

    private var ink: Color {
        guard isEnabled else { return .secondary }
        guard isChosen else { return Theme.accent }
        return scheme == .dark ? .black : .white
    }
}

/// What, how much, and a line about it.
struct SmartAlarmFact: View {
    let title: String
    let value: String
    var note: String?
    /// In line with the words of rows that start with a mark of the dial.
    var isIndented = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if typeSize.isAccessibilitySize {
                name
                amount
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    name
                    Spacer(minLength: 0)
                    amount
                }
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, isIndented ? 30 : 0)
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(note.map { "\(value). \($0)" } ?? value)
    }

    private var name: some View {
        Text(title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
    }

    private var amount: some View {
        Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
    }
}

/// The dial, what it means in one line, and a detail, as at the top of the alarm's page, for the test. At the largest
/// text sizes the words leave the dial and come first.
struct SmartAlarmPicture: View {
    enum Middle {
        case words(SmartAlarmStory.Centre)
        case sign(KeylineIcon, Color)
    }

    let dial: SmartAlarmDialModel
    let middle: Middle
    var headline: SmartAlarmStory.Line?
    var detail: String?
    /// Something is under way, and the headline says what.
    var isWorking = false
    let spoken: String

    private static let size: CGFloat = 264

    @Environment(\.dynamicTypeSize) private var typeSize
    private var isLarge: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: isLarge ? 12 : 4) {
            if isLarge {
                centre(nil)
                words
                SmartAlarmDial(model: dial, size: 230)
            } else {
                SmartAlarmDial(model: dial, size: Self.size) { centre(Self.size) }
                words
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    @ViewBuilder
    private func centre(_ dialSize: CGFloat?) -> some View {
        switch middle {
        case .words(let centre): SmartAlarmCentre(centre: centre, dialSize: dialSize)
        case .sign(let icon, let tint): KeylineGlyph(icon, size: 64, relativeTo: .largeTitle).foregroundStyle(tint)
        }
    }

    @ViewBuilder
    private var words: some View {
        if let headline {
            HStack(spacing: 8) {
                if isWorking { ProgressView() }
                SmartAlarmCentredLine(line: headline, sign: 21, relativeTo: .title3).font(.title3.weight(.semibold))
            }
        }
        if let detail {
            SmartAlarmCentredLine(line: .init(text: detail)).font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: isLarge ? nil : 330)
        }
    }
}
