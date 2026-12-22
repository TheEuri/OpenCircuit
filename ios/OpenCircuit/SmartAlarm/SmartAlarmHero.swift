import SwiftUI
import UIKit

/// The top of the page: the dial, what is going on, and at most one button. At the largest text sizes the words leave
/// the dial and come first: they are the answer, and the dial only repeats it.
struct SmartAlarmHero: View {
    let story: SmartAlarmStory
    let pageWidth: CGFloat
    /// The marks of a morning grow, the first time it is looked at.
    var replays = false
    let perform: (SmartAlarmStory.Action) -> Void
    let iAmUp: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @State private var isRetrying = false

    /// Looking for the strap takes seconds, and every tap would start it over.
    private static let retryTime: Duration = .seconds(10)

    var body: some View {
        VStack(spacing: 0) {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 12) {
                    SmartAlarmCentre(centre: story.centre)
                    verdict
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(story.spoken)
                button
                SmartAlarmDial(model: story.dial, size: side(230), replays: replays)
            } else {
                VStack(spacing: 4) {
                    SmartAlarmDial(model: story.dial, size: side(264), replays: replays) {
                        SmartAlarmCentre(centre: story.centre, dialSize: side(264))
                    }
                    verdict
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(story.spoken)
                button
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// On a narrow page the dial gives way to the time beside its marks.
    private func side(_ largest: CGFloat) -> CGFloat { min(largest, max(pageWidth - 138, 120)) }

    // MARK: The line and the detail

    @ViewBuilder
    private var verdict: some View {
        // New words fade in where the old ones fade out, instead of stretching into each other.
        if let line = story.headline {
            SmartAlarmCentredLine(line: line, sign: 21, relativeTo: .title3)
                .font(.title3.weight(.semibold))
                .id(line.text)
                .transition(.opacity)
        }
        if let detail = story.detail {
            SmartAlarmCentredLine(line: .init(text: detail))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: typeSize.isAccessibilitySize ? nil : 330)
                .id(detail)
                .transition(.opacity)
        }
    }

    // MARK: The button

    /// While the alarm can still be changed, the button belongs to the line above it. From the window on, being up
    /// matters more than anything the line may ask for.
    private var action: SmartAlarmStory.Action? {
        guard let action = story.action, story.canEdit || story.upCancels == nil else { return nil }
        return action == .test && !story.canTest ? nil : action
    }

    @ViewBuilder
    private var button: some View {
        if let action {
            actionButton(action).padding(.top, 12)
        } else if let cancels = story.upCancels {
            upButton(cancels).padding(.top, 20)
        }
    }

    private func actionButton(_ action: SmartAlarmStory.Action) -> some View {
        let isBusy = isRetrying && action == .reconnect
        return Button(isBusy ? String(localized: "Connecting…") : action.title) {
            if action == .reconnect { isRetrying = true }
            perform(action)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .font(.subheadline)
        .tint(Theme.accent)
        .disabled(isBusy)
        .task(id: isRetrying) {
            guard isRetrying else { return }
            try? await Task.sleep(for: Self.retryTime)
            isRetrying = false
        }
    }

    private func upButton(_ cancels: String) -> some View {
        VStack(spacing: 9) {
            Button {
                // Felt as well as seen: whoever taps this may not have opened both eyes yet.
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                iAmUp()
            } label: {
                Text("I'm up")
                    .fontWeight(.semibold)
                    .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Theme.accent)
            SmartAlarmCentredLine(line: .init(text: cancels))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: typeSize.isAccessibilitySize ? nil : 330)
        }
    }
}

// MARK: - Centred words

/// Words in the middle of the page. When they need more than one line, the lines are about equally long: one word left
/// alone under a full line looks like a mistake.
struct SmartAlarmCentredLine: View {
    let line: SmartAlarmStory.Line
    var sign: CGFloat = 13
    var relativeTo: Font.TextStyle = .caption

    var body: some View {
        BalancedLines {
            label(line.text)
            label(longestWord).hidden()
        }
        .multilineTextAlignment(line.tone == .quiet ? .center : .leading)
    }

    private func label(_ text: String) -> some View {
        SmartAlarmLineLabel(line: .init(tone: line.tone, text: text), sign: sign, relativeTo: relativeTo)
    }

    private var longestWord: String {
        line.text.components(separatedBy: " ").max { $0.count < $1.count } ?? line.text
    }
}

/// Its first view, as narrow as the number of its lines allows. The second one is only measured: nothing gets
/// narrower than the longest word.
private struct BalancedLines: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(balanced(proposal, subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let top = CGPoint(x: bounds.midX, y: bounds.minY)
        subviews[0].place(at: top, anchor: .top, proposal: balanced(proposal, subviews))
        subviews[1].place(at: top, anchor: .top, proposal: .unspecified)
    }

    private func balanced(_ proposal: ProposedViewSize, _ subviews: Subviews) -> ProposedViewSize {
        guard let limit = proposal.width, limit.isFinite,
              subviews[0].sizeThatFits(.unspecified).width > limit else { return .unspecified }
        let least: CGFloat = height(of: subviews[0], at: limit)
        var narrow: CGFloat = min(subviews[1].sizeThatFits(.unspecified).width, limit)
        var wide: CGFloat = limit
        while wide - narrow > 1 {
            let middle: CGFloat = (narrow + wide) / 2
            if height(of: subviews[0], at: middle) > least + 1 { narrow = middle } else { wide = middle }
        }
        return ProposedViewSize(width: wide, height: nil)
    }

    private func height(of view: LayoutSubview, at width: CGFloat) -> CGFloat {
        view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }
}
