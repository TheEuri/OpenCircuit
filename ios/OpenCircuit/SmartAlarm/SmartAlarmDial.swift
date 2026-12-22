import OpenCircuitKit
import SwiftUI

/// What the dial shows: one mark for each minute, placed like the minutes of a clock. It covers the hour that ends
/// at the wake-up time, and the five minutes after it.
struct SmartAlarmDialModel: Equatable {
    enum Mark: Equatable {
        /// A minute with nothing to say.
        case quiet
        /// The strap may vibrate early here. Not usable tonight: the same mark without its colour.
        case window(usable: Bool)
        /// The wake-up time: the strap vibrates.
        case strap
        /// The iPhone goes off.
        case phone
        /// The strap vibrated early.
        case called
        /// The wake-up time of a morning on which it had vibrated already.
        case past
        /// The heart rate of that minute, from 0 (the night's lowest) to 1.
        case heard(Double, inWindow: Bool)
        /// Nobody was listening.
        case unheard(inWindow: Bool)
    }

    /// A time written beside its mark.
    struct Label: Equatable {
        let minute: Int
        let time: Date
    }

    /// Sixty, clockwise from the top.
    var marks = [Mark](repeating: .quiet, count: 60)
    var label: Label?

    /// Minutes after the wake-up time that have their place on the dial.
    static let minutesAfter = 5
    /// A calm night fills only part of the marks' length: the scale never spans fewer beats than this.
    static let leastSpan = 20.0

    /// The alarm is off.
    static let off = SmartAlarmDialModel()

    init() {}

    /// - Parameters:
    ///   - windowIsUsable: false draws the window without its colour.
    ///   - phoneAt: when the iPhone goes off; nil when it doesn't.
    ///   - record: what was heard, and when the strap vibrated early.
    ///   - isOver: the night has ended, so a minute without a heart rate is a minute nobody heard.
    init(deadline: Date, windowMinutes: Int, windowIsUsable: Bool = true, phoneAt: Date? = nil,
         record: SmartWakeMorning? = nil, isOver: Bool = false, calendar: Calendar = .current) {
        let top = calendar.component(.minute, from: deadline)
        let called = record?.calledAt.map { Int((deadline.timeIntervalSince($0) / 60).rounded(.up)) }
        let scale = Self.scale(record?.minutes ?? [])
        let phoneMinute = phoneAt.map { Int($0.timeIntervalSince(deadline) / 60) }

        for before in 0..<60 {
            let place = ((top - before) % 60 + 60) % 60
            let inWindow = before > 0 && before <= windowMinutes
            if before == 0 {
                marks[place] = called == nil ? .strap : .past
            } else if before == called {
                marks[place] = .called
            } else if 60 - before <= Self.minutesAfter {
                marks[place] = phoneMinute == 60 - before ? .phone : .quiet
            } else if let level = scale(before) {
                marks[place] = .heard(level, inWindow: inWindow)
            } else if isOver || called.map({ before < $0 }) == true {
                marks[place] = .unheard(inWindow: inWindow)
            } else {
                marks[place] = inWindow ? .window(usable: windowIsUsable) : .quiet
            }
        }
        // Without a delay the iPhone shares the wake-up time's mark.
        if called != nil {
            label = Label(minute: top, time: deadline)
        } else if windowMinutes > 0 {
            label = Label(minute: ((top - windowMinutes) % 60 + 60) % 60,
                          time: deadline.addingTimeInterval(-TimeInterval(windowMinutes * 60)))
        }
    }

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

/// The alarm's own picture, on its screen, on the card and in the explanation. The words around it say the same,
/// so VoiceOver reads only those.
struct SmartAlarmDial<Centre: View>: View {
    let model: SmartAlarmDialModel
    var size: CGFloat = 264
    /// On the card: heavier marks, no times beside them.
    var isSmall = false
    @ViewBuilder var centre: Centre

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<60, id: \.self) { minute in
                let look = look(of: model.marks[minute])
                Capsule()
                    .fill(look.colour)
                    .frame(width: look.width * scale, height: look.length * scale)
                    .offset(y: (look.length * scale - size) / 2)
                    .rotationEffect(.degrees(Double(minute) * 6))
            }
            if !isSmall, let label = model.label {
                let angle = Double(label.minute) * 6 * .pi / 180
                let reach = size / 2 + 12 + 10 * abs(sin(angle))
                Text(SmartAlarmNotice.clock(label.time))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .fixedSize()
                    .offset(x: reach * sin(angle), y: -reach * cos(angle))
            }
            centre
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .spring(duration: 0.45), value: model)
        .accessibilityHidden(Centre.self == EmptyView.self)
    }

    private var scale: CGFloat { size / 264 }

    /// Length and width for a dial of 264 points.
    private func look(of mark: SmartAlarmDialModel.Mark) -> (length: CGFloat, width: CGFloat, colour: Color) {
        let light = Theme.sleep.opacity(0.45), quiet = Color.secondary.opacity(0.35)
        var look: (length: CGFloat, width: CGFloat, colour: Color)
        switch mark {
        case .quiet: look = (10, 3, quiet)
        case .window(let usable): look = (18, 3, usable ? light : quiet)
        case .strap: look = (30, 5, Theme.sleep)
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
    init(model: SmartAlarmDialModel, size: CGFloat = 264, isSmall: Bool = false) {
        self.init(model: model, size: size, isSmall: isSmall) { EmptyView() }
    }
}

/// A mark of the dial beside the words that explain it.
struct SmartAlarmMark: View {
    enum Kind: Equatable, Sendable {
        case window, windowOff, strap, phone
        /// Of a past morning: it waited, or nobody listened.
        case waited, unheard
    }

    let kind: Kind

    var body: some View {
        switch kind {
        case .window: bars(3, 3, 18, Theme.sleep.opacity(0.45))
        case .windowOff: bars(3, 3, 18, .secondary.opacity(0.35))
        case .strap: bars(1, 5, 20, Theme.sleep)
        case .phone: bars(1, 3, 18, .secondary)
        case .waited: bars(1, 3, 18, Theme.sleep.opacity(0.45))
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
