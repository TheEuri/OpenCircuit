import XCTest

/// The iPhone's part of the smart wake alarm for real, on a simulator with iOS 26 or later: iOS's question, the
/// person's yes, and the alarm going off with the app closed. No strap is needed: while the strap doesn't hold the
/// alarm, the iPhone goes off at the set time itself. The pictures it keeps show what a person would see.
final class SmartAlarmPhoneUITests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = true
    }

    func test1TheAlarmGoesOffOnALockedIPhoneWithTheAppClosed() throws { try rings(locked: true) }

    func test2TheAlarmGoesOffOnAnUnlockedIPhoneWithTheAppClosed() throws { try rings(locked: false) }

    private func rings(locked: Bool) throws {
        let name = locked ? "locked" : "unlocked"
        let calendar = Calendar.current
        let at = try XCTUnwrap(calendar.nextDate(after: Date().addingTimeInterval(170), matching: DateComponents(second: 0),
                                                 matchingPolicy: .nextTime))
        let app = XCUIApplication()
        app.launchArguments = arguments(for: at, calendar)
        app.launch()

        // Inside its window the alarm's page opens by itself.
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'The iPhone goes off'")).firstMatch
        let allow = app.buttons["Allow"]
        // For half a minute the page waits for the strap before it says that nothing will go off.
        let isAsked = allow.waitForExistence(timeout: 60)
        keep("\(name) 1 page")
        if isAsked {
            allow.tap()
            let yes = springboard.buttons["Allow"]
            XCTAssertTrue(yes.waitForExistence(timeout: 20), "iOS asks: \(springboard.debugDescription)")
            keep("\(name) 2 question")
            if yes.exists { yes.tap() }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the iPhone's alarm is set: \(app.debugDescription)")
        XCTAssertTrue(gone(allow, within: 10), "nothing left to allow")
        keep("\(name) 3 set")
        print("SMARTALARM page \(name): \(app.debugDescription)")

        app.terminate()
        if locked { XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")) }
        XCTAssertGreaterThan(at.timeIntervalSinceNow, 1, "set before its time")
        Thread.sleep(forTimeInterval: max(0, at.timeIntervalSinceNow + 4))
        keep("\(name) 4 goes off")
        let title = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Time to wake up'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 25), "the alarm shows: \(springboard.debugDescription)")
        print("SMARTALARM late by \(Date().timeIntervalSince(at)) s at most, \(name)")
        keep("\(name) 5 a little later")

        let stop = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'stop'")).firstMatch
        if stop.waitForExistence(timeout: 5) { stop.tap() }
        Thread.sleep(forTimeInterval: 2)
        keep("\(name) 6 stopped")
        XCTAssertFalse(title.exists, "stopped by the person")
    }

    /// The alarm as the edit sheet would have saved it, for every day at that minute.
    private func arguments(for at: Date, _ calendar: Calendar) -> [String] {
        let minute = calendar.component(.hour, from: at) * 60 + calendar.component(.minute, from: at)
        let settings = "{\"isOn\":true,\"minuteOfDay\":\(minute),\"windowMinutes\":15,\"weekdays\":[1,2,3,4,5,6,7],"
            + "\"phoneRings\":true,\"phoneDelayMinutes\":2,\"pattern\":\"steady\"}"
        let hex = Data(settings.utf8).map { String(format: "%02x", $0) }.joined()
        return ["-onboarding.completed.v2", "YES", "-device.activeChoice.v1", "helioStrap",
                "-helio.peripheralID.v1", "11111111-2222-3333-4444-555555555555",
                "-smartAlarm.settings.v1", "<\(hex)>", "-smartAlarm.opened.v1", "0",
                "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    }

    private func gone(_ element: XCUIElement, within seconds: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while element.exists, Date() < end { Thread.sleep(forTimeInterval: 0.5) }
        return !element.exists
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
