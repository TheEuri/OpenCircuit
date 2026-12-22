import OpenCircuitKit
import SwiftUI
import UIKit
import UserNotifications
import XCTest
@testable import OpenCircuit

/// The alarm's page and its card, in every made-up state: nothing gets wider than its place at any text size, the
/// button of the morning needs no scrolling, and the buttons do what they say. Then where and when the alarm shows up.
@MainActor
final class SmartAlarmScreenTests: XCTestCase {
    private let states = SmartAlarmDemo.State.allCases
    private let texts: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility2, .accessibility5]
    /// An iPhone 17, an iPhone SE, and an iPhone SE with Display Zoom.
    private let pages: [CGFloat] = [402, 375, 320]
    /// What a list and a tab leave free on both sides.
    private let margins: CGFloat = 32

    private func story(_ state: SmartAlarmDemo.State) -> SmartAlarmStory {
        let demo = SmartAlarmDemo.snapshot(state)
        return .tell(demo.snapshot, at: demo.moment.now)
    }

    private func hero(_ state: SmartAlarmDemo.State, page: CGFloat) -> some View {
        SmartAlarmHero(story: story(state), pageWidth: page, perform: { _ in }, iAmUp: {})
    }

    /// The size a view takes when it is offered this width and any height.
    private func fit(_ view: some View, width: CGFloat, text: DynamicTypeSize) -> CGSize {
        UIHostingController(rootView: view.dynamicTypeSize(text)).sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    // MARK: Room

    func testTheHeroFitsItsPageInEveryState() {
        for state in states where state != .first {
            for page in pages {
                for text in texts {
                    let taken = fit(hero(state, page: page), width: page - margins, text: text)
                    XCTAssertLessThanOrEqual(taken.width, page - margins + 0.5, "\(state) on \(page), \(text)")
                }
            }
        }
    }

    /// Below its bars an iPhone SE has about 550 points. Half asleep, nobody scrolls.
    func testTheButtonOfTheMorningNeedsNoScrolling() {
        for state in [SmartAlarmDemo.State.searching, .vibrating, .vibrated, .due] {
            XCTAssertNotNil(story(state).upCancels, "\(state)")
            for text in [DynamicTypeSize.large, .xxxLarge] {
                XCTAssertLessThan(fit(hero(state, page: 375), width: 375 - margins, text: text).height, 540, "\(state), \(text)")
            }
        }
    }

    func testTheCardFitsInEveryState() {
        for state in states {
            let card = SmartAlarmCard(story: story(state))
            for page in pages {
                for text in texts {
                    let taken = fit(card, width: page - margins, text: text)
                    XCTAssertLessThanOrEqual(taken.width, page - margins + 0.5, "\(state) on \(page), \(text)")
                }
            }
            XCTAssertLessThan(fit(card, width: 370, text: .large).height, 190, "\(state)")
        }
    }

    func testTheRowsFitInEveryState() {
        for state in states {
            for row in story(state).rows {
                for page in pages {
                    for text in texts {
                        // A list's own insets, inside its margins.
                        let room = page - margins - 40
                        XCTAssertLessThanOrEqual(fit(SmartAlarmRowView(row: row), width: room, text: text).width, room + 0.5,
                                                 "\(state), \(row.title) on \(page), \(text)")
                    }
                }
            }
        }
    }

    func testEveryStateDrawsInBothAppearances() throws {
        for state in states {
            for scheme in [ColorScheme.light, .dark] {
                let page = VStack(spacing: 24) {
                    hero(state, page: 402)
                    SmartAlarmCard(story: story(state))
                    ForEach(story(state).rows) { SmartAlarmRowView(row: $0) }
                }
                .frame(width: 370)
                .environment(\.colorScheme, scheme)
                let image = try XCTUnwrap(ImageRenderer(content: page).uiImage, "\(state), \(scheme)")
                XCTAssertGreaterThan(image.size.height, 300, "\(state), \(scheme)")
            }
        }
    }

    /// One word alone under a full line looks like a mistake.
    func testCentredWordsBreakIntoLinesOfAboutTheSameLength() {
        let text = "Cancels the 7:02 iPhone alarm. The strap still vibrates at 7:00."
        let plain = fit(Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true), width: 330, text: .large)
        let balanced = fit(SmartAlarmCentredLine(line: .init(text: text)).font(.footnote), width: 330, text: .large)
        XCTAssertEqual(balanced.height, plain.height, accuracy: 1, "no line more than it needs")
        let oneLine = fit(Text(text).font(.footnote).fixedSize(), width: 2_000, text: .large)
        XCTAssertLessThan(balanced.width, oneLine.width * 0.62, "two halves, not a full line and a rest")
        let short = fit(SmartAlarmCentredLine(line: .init(tone: .good, text: "All set"), sign: 21, relativeTo: .title3), width: 330, text: .large)
        XCTAssertLessThan(short.height, 40, "a short line stays one line")
    }

    // MARK: The page itself

    private func open(_ state: SmartAlarmDemo.State, _ actions: SmartAlarmActions? = nil,
                      with change: (inout SmartAlarmSnapshot) -> Void = { _ in }) -> (UIWindow, UIView) {
        let demo = SmartAlarmDemo.snapshot(state)
        var snapshot = demo.snapshot
        change(&snapshot)
        return host(NavigationStack {
            SmartAlarmScreen(snapshot: snapshot, actions: actions ?? SmartAlarmActions(), moment: demo.moment)
        })
    }

    private func host(_ view: some View) -> (UIWindow, UIView) {
        AccessibilityTestSupport.enableAutomation()
        let controller = UIHostingController(rootView: view)
        // Tall enough for a lazy list to have all of its rows.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 1_600))
        window.rootViewController = controller
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene { window.windowScene = scene }
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        pump()
        return (window, controller.view)
    }

    private func pump(_ seconds: TimeInterval = 1) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testEveryStateHasItsAnswerAndItsButtons() {
        for state in states where state != .first {
            let (window, view) = open(state)
            defer { window.isHidden = true }
            let story = self.story(state), labels = AccessibilityTestSupport.labels(in: view)
            XCTAssertTrue(labels.contains(story.spoken), "\(state): the answer in one sentence, in \(labels)")
            XCTAssertEqual(labels.contains("Edit"), story.canEdit, "\(state): \(labels)")
            XCTAssertEqual(labels.contains("How it works"), story.showsControls, "\(state): \(labels)")
            let isUpOffered = story.upCancels != nil && (story.action == nil || !story.canEdit)
            XCTAssertEqual(labels.contains("I'm up"), isUpOffered, "\(state): \(labels)")
            if let action = story.action, !isUpOffered {
                XCTAssertTrue(labels.contains(action.title), "\(state): the line asks for something, so its button is there, in \(labels)")
            }
            for row in story.rows {
                XCTAssertTrue(labels.contains { $0.contains(row.title) && $0.contains(row.value) }, "\(state): \(row.title), in \(labels)")
            }
        }
    }

    func testTheButtonsDoWhatTheySay() {
        var done: [String] = []
        var actions = SmartAlarmActions()
        actions.iAmAwake = { done.append("up") }
        actions.unskip = { done.append("undo") }
        actions.skipNext = { done.append("skip") }
        let taps: [(state: SmartAlarmDemo.State, label: String)] = [
            (.vibrated, "I'm up"), (.up, "Undo"), (.up, "Don't vibrate at"), (.skipped, "Undo"),
        ]
        for tap in taps {
            let (window, view) = open(tap.state, actions)
            XCTAssertTrue(AccessibilityTestSupport.activate(label: tap.label, in: view),
                          "\(tap.state): \(tap.label), in \(AccessibilityTestSupport.labels(in: view))")
            window.isHidden = true
        }
        XCTAssertEqual(done, ["up", "undo", "skip", "undo"])
    }

    /// The test may go on without its sheet. Only the person can end it.
    func testATestThatWaitsForItsAnswerComesBackByItself() {
        func opensASheet(_ phase: SmartAlarmRehearsal.Phase) -> Bool {
            let (window, _) = open(.evening) { $0.rehearsal = phase }
            let isOpen = window.rootViewController?.presentedViewController != nil
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            return isOpen
        }
        let plan = SmartAlarmRehearsal.plan(at: Date())
        XCTAssertTrue(opensASheet(.asking(plan)))
        XCTAssertTrue(opensASheet(.failed), "nothing will go off, and whoever waits for it has to know")
        XCTAssertFalse(opensASheet(.waiting(plan)))
        XCTAssertFalse(opensASheet(.idle))
    }

    // MARK: Turning it off

    private func skip(_ change: (inout SmartAlarmSnapshot) -> Void) -> SmartAlarmSkip? {
        let demo = SmartAlarmDemo.snapshot(.evening)
        var snapshot = demo.snapshot
        change(&snapshot)
        return SmartAlarmSkip(snapshot, at: demo.moment.now)
    }

    func testTheQuestionOffersAFreeMorningAndSaysWhenTheAlarmComesBack() throws {
        let evening = SmartAlarmDemo.snapshot(.evening).snapshot
        let deadline = try XCTUnwrap(evening.next?.deadline)
        let after = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: deadline))
        let offer = try XCTUnwrap(skip { _ in })
        XCTAssertEqual(offer.title, "Skip only tomorrow")
        XCTAssertEqual(offer.consequence, "If you skip, the next one is \(SmartAlarmStory.weekday(after)).")
        XCTAssertEqual(SmartAlarmSkip(evening, at: deadline.addingTimeInterval(-3_600))?.title, "Skip only today", "after midnight")
        XCTAssertNil(skip { $0.skipped = deadline }, "there is room for one skipped morning")
        XCTAssertNil(skip { $0.next = nil })
    }

    func testAnAlarmForOneDayOfTheWeekNamesTheDate() throws {
        let deadline = try XCTUnwrap(SmartAlarmDemo.snapshot(.evening).snapshot.next?.deadline)
        let day = SmartAlarmStory.weekday(deadline)
        let offer = try XCTUnwrap(skip { $0.settings.weekdays = [Calendar.current.component(.weekday, from: deadline)] })
        XCTAssertTrue(offer.consequence.contains(day))
        XCTAssertNotEqual(offer.consequence, "If you skip, the next one is \(day).", "that would read as the one being skipped")
    }

    func testTheTestSaysWhenItWas() throws {
        let now = SmartAlarmDemo.snapshot(.evening).moment.now
        let days = { Calendar.current.date(byAdding: .day, value: -$0, to: now) }
        XCTAssertEqual(SmartAlarmControls.tested(nil, at: now), "Not tested yet")
        XCTAssertEqual(SmartAlarmControls.tested(days(0), at: now), "Tested today")
        XCTAssertEqual(SmartAlarmControls.tested(days(1), at: now), "Tested yesterday")
        let older = try XCTUnwrap(days(9))
        XCTAssertEqual(SmartAlarmControls.tested(older, at: now), "Tested on \(older.formatted(.dateTime.day().month()))")
    }

    func testTheSwitchNamesTheDaysAsTheEditSheetDoes() {
        let (window, view) = open(.evening) { $0.settings.weekdays = [2, 4, 6] }
        defer { window.isHidden = true }
        let days = SmartAlarmDraft.daysText([2, 4, 6]), labels = AccessibilityTestSupport.labels(in: view)
        XCTAssertTrue(labels.contains { $0.contains(days) }, "\(days), in \(labels)")
    }

    // MARK: Where it shows up

    /// The ring's app has no card. The strap's has it as soon as the strap is chosen, with nothing else redrawn.
    func testTheCardComesAndGoesWithTheStrap() throws {
        let suite = "SmartAlarmScreenTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = URL.temporaryDirectory.appending(path: "SmartAlarmScreenTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let alarm = SmartAlarmController(.init(
            defaults: defaults, strapInUse: { false }, bedtime: { nil }, slot: { _ in FakeAlarmSlot { Date() } }, sounder: FakeSounder(),
            awake: FakeAwake(), noticeCenter: FakeNoticeCenter(), nights: SmartAlarmNights(defaults: defaults, folder: folder),
            syncAfterNight: {}, ticksByItself: false))
        let choice = ActiveDeviceChoiceStore(defaults: defaults, neverHadRing: { true })
        let (window, view) = host(SmartAlarmLive(choice: choice, alarm: { alarm }) { snapshot, _, moment in
            SmartAlarmCard(story: .tell(snapshot, at: moment.now, isSettling: moment.isSettling))
        })
        defer { window.isHidden = true }
        func isThere() -> Bool { AccessibilityTestSupport.labels(in: view).contains { $0.hasPrefix("Smart wake alarm") } }
        XCTAssertFalse(isThere())
        choice.set(.helioStrap)
        pump()
        XCTAssertTrue(isThere(), "\(AccessibilityTestSupport.labels(in: view))")
        choice.set(.ringConn)
        pump()
        XCTAssertFalse(isThere())
    }

    // MARK: Coming to the app

    func testOnlySomeoneWhoComesToTheAppIsSentToThePage() {
        let arrival = SmartAlarmArrival()
        func goesThrough(_ phases: ScenePhase...) -> Bool {
            var isArrival = false
            for phase in phases { isArrival = arrival.phaseChanged(to: phase) }
            return isArrival
        }
        XCTAssertTrue(goesThrough(.inactive, .active), "the app was started")
        XCTAssertFalse(goesThrough(.inactive, .active), "Control Center, or a system alert")
        XCTAssertTrue(goesThrough(.inactive, .background, .inactive, .active))
        XCTAssertFalse(goesThrough(.inactive, .background))
        arrival.linkOpened()
        XCTAssertFalse(goesThrough(.inactive, .active), "a tap on a widget has chosen another page")
        arrival.linkOpened()
        XCTAssertTrue(goesThrough(.inactive, .background, .inactive, .active), "a link followed while the app was in use is over")
    }

    /// The cards and the page read the same answer, so a card that warns never opens a page that still waits.
    func testBluetoothGetsItsSecondsEachTimeTheAppComesToTheFront() async {
        let arrival = SmartAlarmArrival(settlingTime: .milliseconds(100))
        func settles() async -> Bool {
            for _ in 0..<100 where arrival.isSettling { try? await Task.sleep(for: .milliseconds(50)) }
            return !arrival.isSettling
        }
        XCTAssertTrue(arrival.isSettling)
        _ = arrival.phaseChanged(to: .active)
        XCTAssertTrue(arrival.isSettling)
        var isOver = await settles()
        XCTAssertTrue(isOver)

        _ = arrival.phaseChanged(to: .inactive)
        _ = arrival.phaseChanged(to: .active)
        XCTAssertFalse(arrival.isSettling, "behind Control Center the app stayed in use")

        _ = arrival.phaseChanged(to: .background)
        XCTAssertTrue(arrival.isSettling, "the first look back finds it")
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(arrival.isSettling, "the seconds begin when someone is looking")
        _ = arrival.phaseChanged(to: .active)
        isOver = await settles()
        XCTAssertTrue(isOver)
    }

    func testATapOnOneOfItsNoticesLeadsToThePage() {
        let deadline = Date(timeIntervalSinceReferenceDate: 800_000_000), tap = UNNotificationDefaultActionIdentifier
        let notice = SmartAlarmNotice.deadline(deadline: deadline, phoneAt: deadline.addingTimeInterval(120)).identifier
        XCTAssertTrue(SmartAlarmPlaces.leadsToPage(notice, action: tap))
        XCTAssertFalse(SmartAlarmPlaces.leadsToPage(notice, action: SmartAlarmNotice.awakeAction))
        XCTAssertFalse(SmartAlarmPlaces.leadsToPage(notice, action: UNNotificationDismissActionIdentifier))
        XCTAssertFalse(SmartAlarmPlaces.leadsToPage("headache.signs", action: tap), "another feature's notice")

        // Whether the page had opened before plays no part.
        let arrival = SmartAlarmArrival()
        var opened = 0
        arrival.noticeTapped()
        let (window, _) = host(SmartAlarmWatch(today: .constant(nil), arrival: arrival) { opened += 1 })
        defer { window.isHidden = true }
        XCTAssertEqual(opened, 1, "tapped before the app had drawn anything")
        arrival.noticeTapped()
        pump()
        XCTAssertEqual(opened, 2)

        let mark = SmartAlarmArrival.Mark()
        arrival.pageOnScreen = mark
        arrival.noticeTapped()
        pump()
        XCTAssertEqual(opened, 2, "the page is on screen already")
        withExtendedLifetime(mark) {}
    }

    // MARK: When

    func testTodayHasTheCardFromTheEveningUntilTheIPhoneHasGoneOff() throws {
        var snapshot = SmartAlarmDemo.snapshot(.evening).snapshot
        let deadline = try XCTUnwrap(snapshot.next?.deadline)
        func shows(_ seconds: TimeInterval) -> Bool { SmartAlarmPlaces.isOnToday(snapshot, at: deadline.addingTimeInterval(seconds)) }
        XCTAssertFalse(shows(-10 * 3600 - 1))
        XCTAssertTrue(shows(-10 * 3600))
        XCTAssertTrue(shows(119), "the iPhone is still to come")
        XCTAssertFalse(shows(120))
        snapshot.settings.phoneRings = false
        XCTAssertTrue(shows(-1))
        XCTAssertFalse(shows(0), "with the iPhone silent the strap is the last one")
        snapshot.next = nil
        XCTAssertFalse(shows(-3600), "off, or every morning skipped")
    }

    func testThePageOpensByItselfAroundTheWakeUpTimeAndOnlyOnce() throws {
        var snapshot = SmartAlarmDemo.snapshot(.vibrated).snapshot
        let deadline = try XCTUnwrap(snapshot.next?.deadline)
        func opens(_ seconds: TimeInterval, last: Date? = nil) -> Date? {
            SmartAlarmPlaces.opens(snapshot, at: deadline.addingTimeInterval(seconds), lastOpened: last)
        }
        XCTAssertNil(opens(-15 * 60 - 1), "whoever looks at three in the morning gets the app as always")
        XCTAssertEqual(opens(-15 * 60), deadline)
        XCTAssertEqual(opens(60), deadline)
        XCTAssertNil(opens(120))
        XCTAssertNil(opens(-60, last: deadline), "whoever went back isn't sent there again")
        XCTAssertEqual(opens(-60, last: deadline.addingTimeInterval(-86_400)), deadline, "the next morning is another one")
        snapshot.next = nil
        XCTAssertNil(opens(-60))
    }
}
