import XCTest
@testable import OpenCircuit

final class HelioSetupCopyTests: XCTestCase {
    /// The snippet the "Copy key snippet" button copies must be the guide's Method 1 snippet, byte for byte.
    func testKeySnippetIsInTheKeyGuideExactly() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let doc = try String(contentsOf: repo.appendingPathComponent("docs/HELIO_KEY_EXTRACTION.md"), encoding: .utf8)
        XCTAssertFalse(HelioKeySnippet.text.isEmpty)
        XCTAssertTrue(doc.contains(HelioKeySnippet.text), "the guide's snippet and HelioKeySnippet.text drifted")
        XCTAssertTrue(doc.contains("```javascript\n" + HelioKeySnippet.text + "\n```"), "the snippet is the whole code block")
    }

    func testStrapFirstStepsUseTheSetupVariant() {
        let steps = ActiveDeviceChoice.helioStrap.firstSteps
        XCTAssertEqual(steps, [HelioStatus.keyOriginCopy, HelioStatus.dontUnpairCopy, HelioStatus.zeppCoexistCopy])
        XCTAssertFalse(steps.contains(HelioStatus.zeppBluetoothCopy))
        XCTAssertTrue(HelioStatus.zeppCoexistCopy.contains("Zepp can stay installed"))
        XCTAssertFalse(HelioStatus.zeppCoexistCopy.contains("delete the Zepp app"))
    }

    func testBusyAndNotFoundStatusesKeepTheDirectInstruction() {
        let busy = HelioStatus.from(connection: .connected, phase: .strapBusy, hasKey: true, keyRejected: false, hasSavedStrap: true)
        let notFound = HelioStatus.from(connection: .notFound, phase: nil, hasKey: true, keyRejected: false, hasSavedStrap: true)
        // Smart wake alarm: Zepp stays open next to OpenCircuit, so the instruction is to try again.
        for status in [busy, notFound] {
            XCTAssertTrue(status.detail?.contains("wait a minute and try again") == true)
        }
    }

    /// Smart wake alarm: Zepp shares the strap's link, so nothing asks anyone to close it, delete it or turn its
    /// Bluetooth off.
    func testNothingAsksAnyoneToCloseZepp() {
        let copy = [HelioStatus.zeppBluetoothCopy, HelioStatus.zeppCoexistCopy] + ActiveDeviceChoice.helioStrap.firstSteps
        for text in copy {
            for advice in ["close Zepp", "delete the Zepp app", "Bluetooth for Zepp", "Zepp ▸ Bluetooth"] {
                XCTAssertFalse(text.contains(advice), "\(advice): \(text)")
            }
        }
        for text in [HelioStatus.zeppBluetoothCopy, HelioStatus.zeppCoexistCopy] {
            XCTAssertTrue(text.contains("open") && text.contains("wait a minute and try again"), text)
        }
    }

    /// A key the strap has accepted before is tried on and on. When that goes on failing, the screens say so: Today
    /// keeps the card, with the way to a new key or to another try on it.
    func testLoginsThatGoOnFailingAreSaid() {
        func status(_ trouble: HelioSession.LoginTrouble?) -> HelioStatus {
            HelioStatus.from(connection: .connected, phase: .authenticating, hasKey: true, keyRejected: false,
                             hasSavedStrap: true, loginTrouble: trouble)
        }
        XCTAssertEqual(status(nil).kind, .authenticating)
        XCTAssertNil(status(nil).detail)
        XCTAssertFalse(TodayDeviceCard.strapInline(status(nil).kind, hasRecordingWarnings: false))

        XCTAssertEqual(status(.refused).kind, .keyRejected)
        XCTAssertEqual(status(.refused).title, HelioStatus.rejected.title)
        XCTAssertEqual(status(.refused).detail, HelioStatus.keepsRefusingCopy, "and that it goes on trying")
        XCTAssertEqual(status(.unanswered), HelioStatus.busy)
        for trouble in [HelioSession.LoginTrouble.refused, .unanswered] {
            XCTAssertTrue(TodayDeviceCard.strapInline(status(trouble).kind, hasRecordingWarnings: false), "\(trouble)")
        }
    }

    /// The phase alone says "Checking the key…" for as long as that goes on, so whoever shows the strap's state has to
    /// pass the trouble too: Today, the strap's own screens, the alarm's page.
    func testEveryScreenHearsOfLoginsThatGoOnFailing() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenCircuit")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var screens = Set<String>()
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for call in source.components(separatedBy: "HelioStatus.from(").dropFirst() {
                var depth = 1
                let arguments = call.prefix { character in
                    if character == "(" { depth += 1 }
                    if character == ")" { depth -= 1 }
                    return depth > 0
                }
                XCTAssertTrue(arguments.contains("loginTrouble:"), file.lastPathComponent)
                screens.insert(file.lastPathComponent)
            }
        }
        for screen in ["ContentView.swift", "HelioConnectionCard.swift", "HelioSetupView.swift", "SmartAlarmApp.swift"] {
            XCTAssertTrue(screens.contains(screen), screen)
        }
    }
}
