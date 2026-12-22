import OpenCircuitKit
import SwiftUI

/// What the dial shows: one mark for each minute, placed like the minutes of a clock. It covers the last hour
/// before the wake-up time, and the five minutes after it.
struct SmartAlarmDialModel: Hashable {
    enum Mark: Hashable {
        /// A minute with nothing to say.
        case quiet
        /// The strap may vibrate early here. Not usable tonight: the same mark without its colour.
        case window(usable: Bool)
        /// The wake-up time. Without its colour while the strap doesn't have the alarm.
        case strap(isSet: Bool)
        /// The iPhone goes off.
        case phone
        /// The strap vibrated early.
        case called
        /// The wake-up time of a morning on which it had vibrated already.
        case past
        /// The heart rate of that minute, from 0 (the lowest one) to 1.
        case heard(Double, inWindow: Bool)
        /// The minute is over, and nobody was listening.
        case unheard(inWindow: Bool)
    }

    /// A time written beside its mark.
    struct Label: Hashable {
        let minute: Int
        let time: Date
    }

    /// Sixty, clockwise from the top.
    var marks = [Mark](repeating: .quiet, count: 60)
    /// Where the wake-up time is.
    var top = 0
    var label: Label?

    /// Minutes after the wake-up time that have their place on the dial.
    static let minutesAfter = 5
    /// A calm hour fills only part of the marks' length: the scale never spans fewer beats than this.
    static let leastSpan = 20.0

    /// The alarm is off.
    static let off = SmartAlarmDialModel()

    init() {}

    /// - Parameters:
    ///   - windowIsUsable: false draws the window without its colour.
    ///   - phoneAt: when the iPhone goes off; nil when it doesn't.
    ///   - record: what was heard, and when the strap vibrated early.
    ///   - over: the minutes up to here are over, and show what was heard in them; nil for an evening.
    init(deadline: Date, windowMinutes: Int, strapIsSet: Bool = true, windowIsUsable: Bool = true, phoneAt: Date? = nil,
         record: SmartWakeMorning? = nil, over: Date? = nil, calendar: Calendar = .current) {
        top = calendar.component(.minute, from: deadline)
        let called = record?.calledAt.map { Self.minutes(from: $0, to: deadline) }
        let level = Self.scale(record?.minutes ?? [])
        // The minute that is under way isn't over.
        let firstOver = over.map { Self.minutes(from: $0, to: deadline) + 1 } ?? .max

        for before in 0..<60 {
            let place = Self.place(before, top)
            let inWindow = before > 0 && before <= windowMinutes
            if before == 0 {
                marks[place] = called == nil ? .strap(isSet: strapIsSet) : .past
            } else if before == called {
                marks[place] = .called
            } else if 60 - before <= Self.minutesAfter {
                marks[place] = .quiet
            } else if before >= firstOver {
                marks[place] = level(before).map { .heard($0, inWindow: inWindow) } ?? .unheard(inWindow: inWindow)
            } else {
                marks[place] = inWindow ? .window(usable: windowIsUsable) : .quiet
            }
        }
        // Without a delay the iPhone shares the wake-up time's mark.
        if let after = phoneAt.map({ Int($0.timeIntervalSince(deadline) / 60) }), (1...Self.minutesAfter).contains(after) {
            marks[Self.place(-after, top)] = .phone
        }
        if called != nil {
            label = Label(minute: top, time: deadline)
        } else if windowMinutes > 0 {
            label = Label(minute: Self.place(windowMinutes, top), time: deadline.addingTimeInterval(-TimeInterval(windowMinutes * 60)))
        }
    }

    /// Which minute before the deadline a moment lies in: 1 for the last one. The words count the same way.
    static func minutes(from time: Date, to deadline: Date) -> Int {
        Int((deadline.timeIntervalSince(time) / 60).rounded(.up))
    }

    /// On the clock face, so many minutes before the wake-up time.
    private static func place(_ before: Int, _ top: Int) -> Int { ((top - before) % 60 + 60) % 60 }

    /// Where a mark comes in time: 0 for the oldest minute.
    func order(of minute: Int) -> Int { (minute - top - Self.minutesAfter - 1 + 120) % 60 }

    /// The level of the minute that lies this many minutes before the wake-up time; nil when it wasn't heard.
    private static func scale(_ minutes: [Int]) -> (Int) -> Double? {
        let heard = minutes.filter { $0 > 0 }
        guard let low = heard.min(), let high = heard.max() else { return { _ in nil } }
        let span = max(Double(high - low), leastSpan)
        return { before in
            let index = minutes.count - before
            guard minutes.indices.contains(index), minutes[index] > 0 else { return nil }
            return Double(minutes[index] - low) / span
        }
    }
}

/// The alarm's own picture, on its screen, on the card and in the explanation: the last hour before the wake-up
/// time, bent into a clock face. It is made of separate marks, never an arc, so nobody takes it for a score. The
/// words around it say the same, so VoiceOver reads only those.
struct SmartAlarmDial<Centre: View>: View {
    private let model: SmartAlarmDialModel
    private let size: CGFloat
    /// On the card: heavier marks, no times beside them.
    private let isSmall: Bool
    private let centre: Centre

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    /// False only until the marks of a morning have begun to grow.
    @State private var isGrown: Bool

    /// - Parameter replays: the marks grow one after the other, oldest first: the first look at a morning.
    init(model: SmartAlarmDialModel, size: CGFloat = 264, isSmall: Bool = false, replays: Bool = false,
         @ViewBuilder centre: () -> Centre) {
        self.model = model
        self.size = size
        self.isSmall = isSmall
        self.centre = centre()
        _isGrown = State(initialValue: !replays)
    }

    var body: some View {
        ZStack {
            // Without motion the new state fades in; with it, each mark changes on its own.
            ring.id(reduceMotion ? model : nil).transition(.opacity)
            if !isSmall, let label = model.label { time(label) }
            centre
        }
        .frame(width: size, height: size)
        // Room for the time beside the marks.
        .padding(.vertical, isSmall ? 0 : 22)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : nil, value: model)
        .accessibilityHidden(Centre.self == EmptyView.self)
        .onAppear { isGrown = true }
    }

    private var ring: some View {
        ZStack {
            ForEach(0..<60, id: \.self) { minute in
                let look = self.look(of: model.marks[minute])
                let length = (isGrown || reduceMotion ? look.length : look.width) * scale
                Capsule()
                    .fill(look.colour)
                    .frame(width: look.width * scale, height: length)
                    .offset(y: (length - size) / 2)
                    .rotationEffect(.degrees(Double(minute) * 6))
                    .animation(change(of: minute), value: model)
                    .animation(growth(of: minute), value: isGrown)
            }
        }
    }

    private func time(_ label: SmartAlarmDialModel.Label) -> some View {
        let angle = Double(label.minute) * 6 * .pi / 180
        let reach = size / 2 + 12 + 10 * abs(sin(angle))
        return Text(SmartAlarmNotice.clock(label.time))
            .font(.caption).monospacedDigit()
            .foregroundStyle(.secondary)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .fixedSize()
            .offset(x: reach * sin(angle), y: -reach * cos(angle))
    }

    // MARK: Motion

    /// When the strap has confirmed the alarm, the window lights up from its first minute to the wake-up time: the
    /// one flourish of the evening, for the news that matters.
    private func change(of minute: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        switch model.marks[minute] {
        case .window(usable: true), .strap(isSet: true):
            let first = model.order(of: model.label?.minute ?? model.top)
            return .easeOut(duration: 0.25).delay(0.02 * Double(max(0, model.order(of: minute) - first)))
        default:
            return .spring(duration: 0.45)
        }
    }

    private func growth(of minute: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        // The early vibration comes last: it is what the hour led to.
        let turn = model.marks[minute] == .called ? 60 : model.order(of: minute)
        return .spring(duration: 0.5, bounce: 0.1).delay(0.012 * Double(turn))
    }

    // MARK: Looks

    private var scale: CGFloat { size / 264 }

    /// Length and width for a dial of 264 points.
    private func look(of mark: SmartAlarmDialModel.Mark) -> (length: CGFloat, width: CGFloat, colour: Color) {
        let light = SmartAlarmMark.light(contrast), quiet = SmartAlarmMark.quiet
        var look: (length: CGFloat, width: CGFloat, colour: Color)
        switch mark {
        case .quiet: look = (10, 3, quiet)
        case .window(let usable): look = (18, 3, usable ? light : quiet)
        case .strap(let isSet): look = (30, 5, isSet ? Theme.sleep : .secondary)
        case .phone: look = (18, 3, .secondary)
        case .called: look = (34, 5, Theme.sleep)
        case .past: look = (20, 3, light)
        case .heard(let level, let inWindow): look = (8 + 26 * min(max(level, 0), 1), 3, inWindow ? light : quiet)
        case .unheard(let inWindow): look = (3.4, 3.4, inWindow ? light : quiet)
        }
        guard isSmall else { return look }
        look.length *= 1.22
        look.width *= look.width == 5 ? 1.5 : 1.25
        return look
    }
}

extension SmartAlarmDial where Centre == EmptyView {
    init(model: SmartAlarmDialModel, size: CGFloat = 264, isSmall: Bool = false, replays: Bool = false) {
        self.init(model: model, size: size, isSmall: isSmall, replays: replays) { EmptyView() }
    }
}

/// A mark of the dial beside the words that explain it.
struct SmartAlarmMark: View {
    enum Kind: Hashable, Sendable {
        case window, windowOff, strap, strapOff, phone, phoneOff
        /// Of a past morning: it waited, or nobody listened.
        case waited, unheard
    }

    let kind: Kind

    @Environment(\.colorSchemeContrast) private var contrast

    static func light(_ contrast: ColorSchemeContrast) -> Color { Theme.sleep.opacity(contrast == .increased ? 0.75 : 0.45) }
    static let quiet = Color.secondary.opacity(0.35)

    var body: some View {
        switch kind {
        case .window: bars(3, 3, 18, Self.light(contrast))
        case .windowOff: bars(3, 3, 18, Self.quiet)
        case .strap: bars(1, 5, 20, Theme.sleep)
        case .strapOff: bars(1, 5, 20, .secondary)
        case .phone: bars(1, 3, 18, .secondary)
        case .phoneOff: bars(1, 3, 10, Self.quiet)
        case .waited: bars(1, 3, 18, Self.light(contrast))
        case .unheard: bars(1, 4, 4, .secondary)
        }
    }

    private func bars(_ count: Int, _ width: CGFloat, _ height: CGFloat, _ colour: Color) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { _ in Capsule().fill(colour).frame(width: width, height: height) }
        }
        .accessibilityHidden(true)
    }
}
