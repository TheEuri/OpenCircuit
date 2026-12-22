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

    /// A key the strap has accepted before is tried on and on: the screen says so once that isn't working.
    func testAKeyThatKeepsBeingRefusedIsExplained() {
        func status(_ refused: Bool) -> HelioStatus {
            HelioStatus.from(connection: .connected, phase: .authenticating, hasKey: true, keyRejected: false,
                             hasSavedStrap: true, keyKeepsBeingRefused: refused)
        }
        XCTAssertNil(status(false).detail)
        XCTAssertEqual(status(true).kind, .authenticating, "it goes on trying")
        XCTAssertEqual(status(true).detail, HelioStatus.keepsRefusingCopy)
    }
}
